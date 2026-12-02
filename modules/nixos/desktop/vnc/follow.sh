user=$1 output=$2
ctl=(wayvncctl --socket=/run/wayvnc/control)
attached=unknown
wake=true

detach() {
  if [[ -n $attached ]]; then
    "${ctl[@]}" detach >/dev/null 2>&1 || true
    attached=""
  fi
}
trap detach EXIT

# client-list only contains clients that finished VNC authentication. Re-read
# state rather than trusting a connect event: the watcher can restart while a
# viewer or a login is already in progress.
while sleep 1; do
  if ! "${ctl[@]}" -j client-list 2>/dev/null | jq -e 'type == "array" and length > 0' >/dev/null; then
    detach
    wake=true
    continue
  fi

  owner=""
  if [[ $(< /sys/class/tty/tty0/active) == tty1 ]]; then
    if $wake && ! systemctl is-active --quiet greetd.service; then
      systemctl --no-ask-password start --no-block greetd.service || true
    fi
    wake=false
    session=$(loginctl show-seat seat0 -p ActiveSession --value) || session=""
    if [[ -n $session ]]; then
      props=$(loginctl show-session "$session" -p Name -p Active -p TTY -p Service -p Class) || props=""
      if grep -Fxq Active=yes <<< "$props" && grep -Fxq TTY=tty1 <<< "$props" && grep -Fxq Service=greetd <<< "$props"; then
        if grep -Fxq Name=greeter <<< "$props" && grep -Fxq Class=greeter <<< "$props"; then owner=greeter; fi
        if grep -Fxq "Name=$user" <<< "$props" && grep -Fxq Class=user <<< "$props"; then owner=$user; fi
      fi
    fi
  fi

  if [[ -z $owner ]]; then detach; continue; fi
  socket=/run/wayvnc-displays/$owner/wayland
  if [[ ! -S $socket ]]; then detach; continue; fi
  key="$session:$owner:$(stat -c %i "$socket" || true)"
  if [[ $attached == "$key" ]] && "${ctl[@]}" -j output-list 2>/dev/null |
      jq -e --arg name "$output" 'any(.[]; .name == $name and .captured)' >/dev/null; then
    continue
  fi
  detach
  if "${ctl[@]}" attach --output="$output" "$socket"; then
    attached=$key
    echo "Sharing $owner on tty1 ($output)"
  fi
done
