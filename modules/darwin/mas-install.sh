check=false
case "${1:-}" in
  --check) check=true ;;
  "") ;;
  *) echo "usage: mas-install [--check]" >&2; exit 2 ;;
esac

# A check must not ask mas to change the index while diagnosing it. The normal
# run also avoids its asynchronous imports: they can't repair this query in
# time to decide whether to install an app.
if ! installed=$(MAS_NO_AUTO_INDEX=1 mas list); then
  echo "mas: could not list App Store apps, skipping" >&2
  exit 0
fi
status=0

install_app() {
  local name=$1 id=$2 bundle=$3 actual
  # mas right-aligns IDs. Ignore warnings rather than treating them as records.
  if grep -Eq "^ *$id " <<< "$installed"; then
    $check && echo "mas: $name is installed (mas list)"
    return 0
  fi
  if $receipt_fallback && [[ -e $bundle || -L $bundle ]]; then
    actual=$(/usr/bin/mdls -raw -name kMDItemAppStoreAdamID "$bundle" 2>/dev/null) || actual=""
    if [[ -s $bundle/Contents/_MASReceipt/receipt && $actual == "$id" ]]; then
      echo "mas: $name is installed (receipt and ID match; Spotlight query omitted it)"
      return 0
    fi
    echo "warning: mas: $bundle exists but its receipt and App Store ID could not be verified; leaving it untouched" >&2
    status=1
    return 0
  fi
  if $check; then
    echo "mas: would install $name ($id)"
    return 0
  fi
  echo "mas: installing $name ($id)" >&2
  mas install "$id" || status=1
}
