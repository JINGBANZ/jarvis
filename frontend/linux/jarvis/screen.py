"""Takes the picture the server asks for: the active window, or the whole screen."""

import base64
import os

from gi.repository import Gdk, GdkX11, Wnck

LONGEST_SIDE = 2560


def capture(scope, overlay):
    """A base64 JPEG without the overlay in it, or None. Main thread only."""
    picture = _window() if scope == "window" else None
    picture = picture or _monitor(overlay)
    if not picture:
        return None
    scale = LONGEST_SIDE / max(picture.get_width(), picture.get_height())
    if scale < 1:
        picture = picture.scale_simple(int(picture.get_width() * scale), int(picture.get_height() * scale), 2)
    _, jpeg = picture.save_to_bufferv("jpeg", ["quality"], ["85"])
    return base64.b64encode(jpeg).decode()


def _window():
    """The window's own contents, so nothing on top of it is in the picture."""
    window = _front_window()
    if not window:
        return None
    display = Gdk.Display.get_default()
    Gdk.error_trap_push()
    try:
        surface = GdkX11.X11Window.foreign_new_for_display(display, window.get_xid())
        return surface and Gdk.pixbuf_get_from_window(surface, 0, 0, surface.get_width(), surface.get_height())
    finally:
        Gdk.error_trap_pop_ignored()  # It may have closed in the meantime.


def _front_window():
    screen = Wnck.Screen.get_default()
    screen.force_update()
    workspace = screen.get_active_workspace()

    def fits(window):
        return (window and window.get_pid() != os.getpid() and not window.is_minimized()
                and window.get_window_type() in (Wnck.WindowType.NORMAL, Wnck.WindowType.DIALOG)
                and (not workspace or window.is_visible_on_workspace(workspace)))

    windows = [screen.get_active_window(), *reversed(screen.get_windows_stacked())]
    return next(filter(fits, windows), None)


def _monitor(overlay):
    display = Gdk.Display.get_default()
    _, x, y = display.get_default_seat().get_pointer().get_position()
    area = display.get_monitor_at_point(x, y).get_geometry()
    picture = Gdk.pixbuf_get_from_window(Gdk.get_default_root_window(), area.x, area.y, area.width, area.height)
    box = overlay.area()
    if picture and box:
        covered, part = Gdk.rectangle_intersect(area, box)
        if covered:
            scale = picture.get_width() // area.width
            picture.new_subpixbuf((part.x - area.x) * scale, (part.y - area.y) * scale,
                                  part.width * scale, part.height * scale).fill(0x202024FF)
    return picture
