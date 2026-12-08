[[ $TERM_PROGRAM == rex ]] || return 0

rex_scroll_screen_into_history() {
  # ZLE's clear-screen erases visible output. Scrolling the primary screen
  # keeps that output in Rex history and lets ZLE redraw the unsubmitted line.
  zle -I
  printf '\e[H\e[%dS\e[H' "$LINES" > "$TTY"
  zle .reset-prompt
}
zle -N rex_scroll_screen_into_history
for rex_keymap in emacs viins vicmd; do
  bindkey -M "$rex_keymap" '^L' rex_scroll_screen_into_history
done
unset rex_keymap
