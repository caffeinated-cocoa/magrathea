#!/bin/zsh
# Runs a command once nothing else is using the screen, so tests don't disturb each other: Tools/screen.sh COMMAND
lock=$(getconf DARWIN_USER_TEMP_DIR)magrathea-display.lock
zmodload zsh/system || exit 1
# Serialize inspection and replacement. Otherwise a second waiter can remove the new owner's lock.
: >> $lock.guard || exit 1
while true; do
  # Behind the lock screen, windows count as covered and Apple's map draws nothing, so whatever ran would fail or
  # measure too little. Set LOCKED_OK=1 for what doesn't need to be seen, like the iPhone simulator.
  if [[ -z ${LOCKED_OK:-} ]] && ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
    [[ -n ${told:-} ]] || { echo "Waiting for the Mac to be unlocked" >&2; told=1 }
    sleep 5
    continue
  fi
  zsystem flock -f guard $lock.guard || exit 1
  if [[ -d $lock ]]; then
    owner=''
    if [[ -f $lock/pid ]]; then owner=$(<$lock/pid); fi
    if [[ $owner == <1-> ]]; then
      if ! kill -0 $owner 2>/dev/null && [[ $(<$lock/pid) == $owner ]]; then
        rm -f $lock/pid && rmdir $lock 2>/dev/null
      fi
    elif modified=$(stat -f %m $lock 2>/dev/null) && (( $(date +%s) - modified > 10 )); then
      # Stopped between mkdir and writing the pid.
      [[ -f $lock/pid && ! -s $lock/pid ]] && rm -f $lock/pid
      rmdir $lock 2>/dev/null
    fi
  fi
  if mkdir $lock 2>/dev/null; then
    echo $$ > $lock/pid || exit 1
    zsystem flock -u $guard
    break
  fi
  zsystem flock -u $guard
  sleep 2
done
release() {
  zsystem flock -f guard $lock.guard || return
  if [[ -f $lock/pid && $(<$lock/pid) == $$ ]]; then
    rm -f $lock/pid && rmdir $lock
  fi
}
trap release EXIT
trap 'kill $job 2>/dev/null; exit 143' TERM INT
# Nothing takes this long unless it's stuck, and then everything else would wait forever.
"$@" & job=$!
( sleep 2400; kill $job 2>/dev/null && echo "Stopped after 40 minutes" >&2 ) & watch=$!
wait $job; result=$?
pkill -P $watch 2>/dev/null; kill $watch 2>/dev/null
exit $result
