f=$(basename "$1" .html); s=$(grep -oE "<!--[0-9]+,[0-9]+" "$1" | tr -d '<!-')
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --hide-scrollbars --force-device-scale-factor=1 --no-first-run --user-data-dir=/tmp/c-$f --window-size=$s --screenshot=/tmp/png/$f.png "file://$PWD/$1" >/dev/null 2>&1 &
p=$!; for i in $(seq 40); do sleep 0.5; [ -s /tmp/png/$f.png ] && break; done; sleep 0.5; kill $p 2>/dev/null; exit 0
