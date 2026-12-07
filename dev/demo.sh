#!/bin/bash
D="$HOME/.claude/desktop-pet"
send() { while [ -f "$D/rare.request" ]; do sleep 0.2; done; printf '%s' "$1" > "$D/rare.request"; sleep 0.5; }
send "demo:1"
while IFS='|' read -r secs cmd title text; do
  [ -z "$secs" ] && continue
  echo "$title: $text"
  send "say:$title|$text"
  [ "$cmd" != "-" ] && send "$cmd"
  sleep "$secs"
done < "$(dirname "$0")/demo.txt"
send "hide"
send "demo:0"
echo DEMO_DONE
