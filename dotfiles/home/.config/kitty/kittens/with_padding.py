"""Run another kitten's overlay over a pane with kitty's configured padding.

nvim and opencode zero the padding of the pane they run in, and kitty lays an
overlay out from the pane under it, so a prompt opened over either one would
draw in the pane's very corner. While the overlay is open the pane goes back
to window_padding_width, and once it closes, however it closes, the pane gets
back whatever padding it had.

This is its own kitten because one with a UI has no hook in kitty's process
before its overlay opens: main() runs inside the overlay, already sized from
the pane, and handle_result only runs once the overlay has closed.
"""

from kitty.window import Window


def main(args):
    pass


def set_padding(window, padding):
    for edge, width in padding.items():
        window.patch_edge_width("padding", edge, width)
    tab = window.tabref()
    if tab is not None:
        tab.relayout()


def handle_result(args, answer, target_window_id, boss):
    window = boss.window_id_map.get(target_window_id)
    if window is None or len(args) < 2:
        return
    kitten, *kitten_args = args[1:]

    padding = window.padding.serialize()

    # Looked up by id rather than captured, because the pane can close while
    # the overlay is open.
    def restore(window_id, boss):
        pane = boss.window_id_map.get(window_id)
        if pane is not None:
            set_padding(pane, padding)

    # None is no override, which kitty resolves to window_padding_width.
    set_padding(window, dict.fromkeys(padding))

    overlay = None
    try:
        overlay = boss.run_kitten_with_metadata(
            kitten, kitten_args, window=window, action_on_removal=restore
        )
    finally:
        # Nothing will be removed to trigger the restore when the kitten has no
        # UI, so it has already finished, or when its overlay failed to open.
        if not isinstance(overlay, Window):
            restore(window.id, boss)


handle_result.no_ui = True
