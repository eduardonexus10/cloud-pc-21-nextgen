#!/usr/bin/env python3
"""
win11-desktop-wayland.py — Grade nativa de icones da Area de Trabalho Windows 11 em Wayland (GtkLayerShell.Layer.BOTTOM).
- Sempre atras de todas as janelas, sem bordas, transparente sobre swaybg Win11 Bloom Dark.
- Escala automatica 4K (proporcoes Full HD @ 125% em tela 15") vs 1080p.
- Monitora ~/Desktop em tempo real e resolve icones Win11-dark/Win11/hicolor + caminhos absolutos.
"""
import configparser
import os
import re
import shlex
import subprocess
import sys

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
gi.require_version("GtkLayerShell", "0.1")
from gi.repository import Gdk, GdkPixbuf, Gio, GLib, Gtk, GtkLayerShell, Pango

HOME = os.path.expanduser("~")
DESKTOP_DIR = os.path.join(HOME, "Desktop")

PRIORITY_ORDER = [
    "ELDEN RING (Seamless Co-op).desktop",
    "ELDEN RING.desktop",
    "Dublagem PT-BR Elden Ring.desktop",
    "steam.desktop",
    "google-chrome.desktop",
    "Discord.desktop",
    "Antigravity.desktop",
    "God of War.desktop",
    "Hollow Knight Silksong.desktop",
    "The Last of Us Parte II Remastered.desktop",
    "Spacewar.desktop",
    "Voltar Steam SLSsteam.desktop",
]

HIDDEN_FILES = {".directory"}

FIELD_CODES_RE = re.compile(r"\s+%[fFuUdDnNickvm]")


def parse_desktop(path):
    cp = configparser.RawConfigParser(interpolation=None)
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            cp.read_file(f)
    except Exception:
        return None
    if not cp.has_section("Desktop Entry"):
        return None
    sec = cp["Desktop Entry"]
    if sec.get("Hidden", "false").lower() == "true":
        return None
    if sec.get("NoDisplay", "false").lower() == "true":
        return None
    name = sec.get("Name[pt_BR]") or sec.get("Name") or os.path.splitext(os.path.basename(path))[0]
    exec_cmd = sec.get("Exec", "").strip()
    icon_name = sec.get("Icon", "").strip()
    terminal = sec.get("Terminal", "false").lower() == "true"
    if not exec_cmd:
        return None
    return {
        "file": os.path.basename(path),
        "path": path,
        "name": name,
        "exec": exec_cmd,
        "icon": icon_name,
        "terminal": terminal,
    }


def load_desktop_items():
    if not os.path.isdir(DESKTOP_DIR):
        return []
    items = []
    for fn in os.listdir(DESKTOP_DIR):
        if not fn.endswith(".desktop") or fn in HIDDEN_FILES:
            continue
        item = parse_desktop(os.path.join(DESKTOP_DIR, fn))
        if item:
            items.append(item)

    def sort_key(it):
        fn = it["file"]
        try:
            idx = PRIORITY_ORDER.index(fn)
        except ValueError:
            idx = len(PRIORITY_ORDER)
        return (idx, it["name"].lower())

    items.sort(key=sort_key)
    return items


def build_css(font_px, cell_w, cell_h, pad_x, pad_y, radius):
    return f"""
window, .desktop-root {{
    background-color: transparent;
}}
.desktop-tile {{
    background-color: transparent;
    border: 1px solid transparent;
    border-radius: {radius}px;
    padding: {pad_y}px {pad_x}px;
    min-width: {cell_w}px;
    min-height: {cell_h}px;
    transition: background-color 120ms ease;
}}
.desktop-tile:hover {{
    background-color: rgba(255, 255, 255, 0.14);
    border: 1px solid rgba(255, 255, 255, 0.22);
}}
.desktop-tile.selected {{
    background-color: rgba(56, 189, 248, 0.28);
    border: 1px solid rgba(125, 211, 252, 0.65);
}}
.desktop-label {{
    color: #f8fafc;
    font-family: "Inter", sans-serif;
    font-size: {font_px}px;
    font-weight: 500;
    text-shadow: 0 2px 6px rgba(0, 0, 0, 0.92), 0 1px 2px rgba(0, 0, 0, 0.95);
}}
menu {{
    background-color: rgba(28, 32, 42, 0.96);
    border: 1px solid rgba(255, 255, 255, 0.14);
    border-radius: 14px;
    padding: 8px;
    color: #f3f4f6;
    font-family: "Inter", sans-serif;
    font-size: {max(font_px - 1, 13)}px;
}}
menuitem {{
    padding: 10px 18px;
    border-radius: 8px;
}}
menuitem:hover {{
    background-color: rgba(56, 189, 248, 0.28);
}}
""".encode("utf-8")


class Win11Desktop(Gtk.Window):
    def __init__(self):
        super().__init__(type=Gtk.WindowType.TOPLEVEL)
        self.set_title("win11-desktop-wayland")
        self.set_app_paintable(True)
        self.selected_tile = None
        self.tiles = []

        screen = self.get_screen()
        visual = screen.get_rgba_visual()
        if visual is not None and screen.is_composited():
            self.set_visual(visual)

        display = Gdk.Display.get_default()
        mon = display.get_primary_monitor() or display.get_monitor(0)
        geo = mon.get_geometry() if mon else None
        self.scr_w = geo.width if geo else 3840
        self.scr_h = geo.height if geo else 2160
        is_4k = self.scr_w >= 3000

        # Perfil 4K com proporcoes de Full HD @ 125% em tela 15" (~2.5x)
        if is_4k:
            self.icon_size = 96
            self.cell_w = 196
            self.cell_h = 204
            self.font_px = 23
            self.gap_x = 18
            self.gap_y = 14
            self.margin_top = 34
            self.margin_left = 30
            self.bottom_bar = 116
            pad_x, pad_y, radius = 10, 12, 12
        else:
            self.icon_size = 48
            self.cell_w = 102
            self.cell_h = 108
            self.font_px = 12
            self.gap_x = 10
            self.gap_y = 8
            self.margin_top = 18
            self.margin_left = 16
            self.bottom_bar = 58
            pad_x, pad_y, radius = 5, 6, 8

        # Layer Shell: sempre atras das janelas e acima do swaybg
        GtkLayerShell.init_for_window(self)
        GtkLayerShell.set_namespace(self, "win11-desktop-icons")
        GtkLayerShell.set_layer(self, GtkLayerShell.Layer.BOTTOM)
        GtkLayerShell.set_keyboard_mode(self, GtkLayerShell.KeyboardMode.NONE)
        GtkLayerShell.set_exclusive_zone(self, -1)
        for edge in (
            GtkLayerShell.Edge.TOP,
            GtkLayerShell.Edge.BOTTOM,
            GtkLayerShell.Edge.LEFT,
            GtkLayerShell.Edge.RIGHT,
        ):
            GtkLayerShell.set_anchor(self, edge, True)
        GtkLayerShell.set_margin(self, GtkLayerShell.Edge.BOTTOM, self.bottom_bar)

        provider = Gtk.CssProvider()
        provider.load_from_data(build_css(self.font_px, self.cell_w, self.cell_h, pad_x, pad_y, radius))
        Gtk.StyleContext.add_provider_for_screen(
            screen, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        )

        # Configura tema de icones Win11-dark + Papirus + hicolor
        self.icon_theme = Gtk.IconTheme.get_default()
        self.icon_theme.prepend_search_path(os.path.join(HOME, ".local/share/icons"))
        for extra in (
            "/usr/share/icons/Win11/apps/scalable",
            "/usr/share/icons/Win11-dark/apps/scalable",
            "/usr/share/icons/Papirus/64x64/apps",
            "/usr/share/icons/Papirus/48x48/apps",
            "/usr/share/icons/Papirus/32x32/apps",
            "/usr/share/icons/hicolor/256x256/apps",
            "/usr/share/icons/hicolor/512x512/apps",
            "/usr/share/icons/hicolor/128x128/apps",
        ):
            if os.path.isdir(extra):
                self.icon_theme.append_search_path(extra)

        self.root_box = Gtk.EventBox()
        self.root_box.set_visible_window(False)
        self.root_box.get_style_context().add_class("desktop-root")
        self.root_box.add_events(Gdk.EventMask.BUTTON_PRESS_MASK)
        self.root_box.connect("button-press-event", self.on_bg_click)

        self.fixed = Gtk.Fixed()
        self.root_box.add(self.fixed)
        self.add(self.root_box)

        self.populate()

        # Monitorar ~/Desktop em tempo real
        self.monitor = None
        if os.path.isdir(DESKTOP_DIR):
            try:
                gdir = Gio.File.new_for_path(DESKTOP_DIR)
                self.monitor = gdir.monitor_directory(Gio.FileMonitorFlags.NONE, None)
                self.monitor.connect("changed", self.on_dir_changed)
            except Exception:
                pass
        self._reload_timer = 0

        self.show_all()

    def on_dir_changed(self, *_args):
        if self._reload_timer:
            GLib.source_remove(self._reload_timer)
        self._reload_timer = GLib.timeout_add(400, self._do_reload)

    def _do_reload(self):
        self._reload_timer = 0
        self.populate()
        return False

    def resolve_pixbuf(self, icon_name):
        sz = self.icon_size
        candidates = []
        if icon_name:
            if os.path.isabs(icon_name):
                candidates.append(icon_name)
            else:
                candidates.extend([
                    os.path.join(HOME, ".local/share/icons/hicolor/256x256/apps", f"{icon_name}.png"),
                    os.path.join(HOME, ".local/share/icons/hicolor/128x128/apps", f"{icon_name}.png"),
                    os.path.join(HOME, ".local/share/icons/hicolor/512x512/apps", f"{icon_name}.png"),
                    os.path.join(HOME, ".local/share/icons", f"{icon_name}.png"),
                    os.path.join(HOME, ".local/share/icons", f"{icon_name}.svg"),
                    f"/usr/share/icons/Win11/apps/scalable/{icon_name}.svg",
                    f"/usr/share/icons/Win11-dark/apps/scalable/{icon_name}.svg",
                    f"/usr/share/icons/Papirus/64x64/apps/{icon_name}.svg",
                    f"/usr/share/icons/Papirus/48x48/apps/{icon_name}.svg",
                    f"/usr/share/icons/Papirus/16x16/apps/{icon_name}.svg",
                    f"/usr/share/icons/hicolor/512x512/apps/{icon_name}.png",
                    f"/usr/share/icons/hicolor/256x256/apps/{icon_name}.png",
                    f"/usr/share/icons/hicolor/128x128/apps/{icon_name}.png",
                    f"/usr/share/pixmaps/{icon_name}.png",
                    f"/usr/share/pixmaps/{icon_name}.svg",
                ])
        for path in candidates:
            if os.path.isfile(path):
                try:
                    return GdkPixbuf.Pixbuf.new_from_file_at_scale(path, sz, sz, True)
                except Exception:
                    pass
        if icon_name:
            try:
                return self.icon_theme.load_icon(icon_name, sz, Gtk.IconLookupFlags.FORCE_SIZE)
            except Exception:
                pass
        for fallback in ("application-x-executable", "applications-games", "text-x-generic"):
            try:
                return self.icon_theme.load_icon(fallback, sz, Gtk.IconLookupFlags.FORCE_SIZE)
            except Exception:
                pass
        return None

    def populate(self):
        for child in self.fixed.get_children():
            self.fixed.remove(child)
        self.tiles.clear()
        self.selected_tile = None

        items = load_desktop_items()
        usable_h = max(self.scr_h - self.bottom_bar - self.margin_top - 24, self.cell_h)
        max_rows = max(1, usable_h // (self.cell_h + self.gap_y))

        for i, item in enumerate(items):
            col = i // max_rows
            row = i % max_rows
            x = self.margin_left + col * (self.cell_w + self.gap_x)
            y = self.margin_top + row * (self.cell_h + self.gap_y)

            eb = Gtk.EventBox()
            eb.set_visible_window(True)
            eb.get_style_context().add_class("desktop-tile")
            eb.set_tooltip_text(item["name"])

            vbox = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            vbox.set_halign(Gtk.Align.CENTER)
            vbox.set_valign(Gtk.Align.START)

            pb = self.resolve_pixbuf(item["icon"])
            if pb is not None:
                img = Gtk.Image.new_from_pixbuf(pb)
            else:
                img = Gtk.Image.new_from_icon_name("application-x-executable", Gtk.IconSize.DIALOG)
            vbox.pack_start(img, False, False, 0)

            lbl = Gtk.Label(label=item["name"])
            lbl.get_style_context().add_class("desktop-label")
            lbl.set_justify(Gtk.Justification.CENTER)
            lbl.set_line_wrap(True)
            lbl.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
            lbl.set_lines(2)
            lbl.set_ellipsize(Pango.EllipsizeMode.END)
            lbl.set_max_width_chars(14)
            lbl.set_width_chars(12)
            vbox.pack_start(lbl, False, False, 0)

            eb.add(vbox)
            eb.add_events(Gdk.EventMask.BUTTON_PRESS_MASK)
            eb.connect("button-press-event", self.on_tile_click, item)
            self.fixed.put(eb, x, y)
            self.tiles.append(eb)

        self.fixed.show_all()

    def clear_selection(self):
        if self.selected_tile is not None:
            self.selected_tile.get_style_context().remove_class("selected")
            self.selected_tile = None

    def launch_item(self, item):
        cmd = FIELD_CODES_RE.sub("", item["exec"]).strip()
        if item["terminal"]:
            cmd = f"env GDK_SCALE=2 GDK_DPI_SCALE=1.25 QT_SCALE_FACTOR=2.5 xfce4-terminal -e {shlex.quote(cmd)}"
        # Games e wrappers proprios cuidam do proprio DPI; apps GTK/Qt comuns recebem 2.5x (nao herdam 1 do desktop)
        child_env = os.environ.copy()
        child_env["GDK_SCALE"] = "2"
        child_env["GDK_DPI_SCALE"] = "1.25"
        child_env["QT_SCALE_FACTOR"] = "2.5"
        env_prefix = (
            "[ -f /run/user/1001/wayland-session.env ] && . /run/user/1001/wayland-session.env || true; "
            "[ -f /home/user/.config/win11-scale.conf ] && . /home/user/.config/win11-scale.conf || true; "
            f"nohup sh -c {shlex.quote(cmd)} >/dev/null 2>&1 &"
        )
        subprocess.Popen(["/bin/bash", "-lc", env_prefix], cwd=HOME, env=child_env, start_new_session=True)

    def on_tile_click(self, widget, event, item):
        if event.button == 1:
            if event.type == Gdk.EventType.BUTTON_PRESS:
                self.clear_selection()
                widget.get_style_context().add_class("selected")
                self.selected_tile = widget
            elif event.type == Gdk.EventType._2BUTTON_PRESS:
                self.launch_item(item)
            return True
        if event.button == 3:
            self.clear_selection()
            widget.get_style_context().add_class("selected")
            self.selected_tile = widget
            self.show_item_menu(event, item)
            return True
        return False

    def on_bg_click(self, _widget, event):
        if event.button == 1:
            self.clear_selection()
        elif event.button == 3:
            self.clear_selection()
            self.show_bg_menu(event)
        return False

    def show_item_menu(self, event, item):
        menu = Gtk.Menu()
        mi_open = Gtk.MenuItem(label=f"Abrir {item['name']}")
        mi_open.connect("activate", lambda *_: self.launch_item(item))
        menu.append(mi_open)
        mi_ref = Gtk.MenuItem(label="Atualizar ícones")
        mi_ref.connect("activate", lambda *_: self.populate())
        menu.append(mi_ref)
        menu.show_all()
        menu.popup_at_pointer(event)

    def show_bg_menu(self, event):
        menu = Gtk.Menu()
        child_env = os.environ.copy()
        child_env["GDK_SCALE"] = "2"
        child_env["GDK_DPI_SCALE"] = "1.25"
        child_env["QT_SCALE_FACTOR"] = "2.5"
        actions = [
            ("Atualizar ícones", lambda *_: self.populate()),
            ("Abrir Terminal", lambda *_: subprocess.Popen(
                ["/bin/bash", "-lc", "env GDK_SCALE=2 GDK_DPI_SCALE=1.25 QT_SCALE_FACTOR=2.5 xfce4-terminal >/dev/null 2>&1 &"],
                cwd=HOME,
                env=child_env,
                start_new_session=True,
            )),
            ("Abrir Pasta Pessoal", lambda *_: subprocess.Popen(
                ["/bin/bash", "-lc", "env GDK_SCALE=2 GDK_DPI_SCALE=1.25 QT_SCALE_FACTOR=2.5 nemo >/dev/null 2>&1 &"],
                cwd=HOME,
                env=child_env,
                start_new_session=True,
            )),
            ("Alternar 4K / 1080p", lambda *_: subprocess.Popen(
                ["/bin/bash", "-lc", "/usr/local/bin/sunshine-wlr-prep.sh toggle >/dev/null 2>&1 &"],
                cwd=HOME,
                env=child_env,
                start_new_session=True,
            )),
        ]
        for label, cb in actions:
            mi = Gtk.MenuItem(label=label)
            mi.connect("activate", cb)
            menu.append(mi)
        menu.show_all()
        menu.popup_at_pointer(event)


def main():
    win = Win11Desktop()
    win.connect("destroy", Gtk.main_quit)
    Gtk.main()


if __name__ == "__main__":
    main()
