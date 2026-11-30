# Starting and stopping the dev server on a scratch data folder, shared by
# scripts/accept.sh and scripts/browser-check.sh. Sourced, not run. Bash 3.2
# compatible. The caller sets `app_pid=""` and `prog` (the name in messages).

# Prints a free TCP port on 127.0.0.1.
free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

# start_app DATA_DIR PORT LOG: builds nothing; starts the dev server in the
# background with its own data folder and port, and sets app_pid.
start_app() {
  set -m # own process group, so stop_app also stops the asset watchers
  TECHAT_DATA="$1" PORT="$2" MIX_ENV=dev mix phx.server >"$3" 2>&1 &
  app_pid=$!
  set +m
}

# wait_for_http URL SECONDS LOG: waits until URL answers 2xx; fails with the
# server log if it does not within SECONDS or the server exits.
wait_for_http() {
  waited=0
  while ! curl -fsS -o /dev/null "$1" 2>/dev/null; do
    if [ -n "$app_pid" ] && ! kill -0 "$app_pid" 2>/dev/null; then
      echo "$prog: the server exited before $1 answered" >&2
      cat "$3" >&2
      return 1
    fi
    if [ "$waited" -ge "$2" ]; then
      echo "$prog: $1 did not answer within $2s" >&2
      cat "$3" >&2
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

# stop_app: stops the server started by start_app, if any.
stop_app() {
  if [ -z "$app_pid" ]; then return 0; fi
  kill -TERM -- "-$app_pid" 2>/dev/null || kill -TERM "$app_pid" 2>/dev/null || true
  tries=0
  while kill -0 "$app_pid" 2>/dev/null && [ "$tries" -lt 20 ]; do
    sleep 0.5
    tries=$((tries + 1))
  done
  kill -KILL -- "-$app_pid" 2>/dev/null || kill -KILL "$app_pid" 2>/dev/null || true
  wait "$app_pid" 2>/dev/null || true
  app_pid=""
}
