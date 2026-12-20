{ inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      rev = inputs.perkeep-src.shortRev or inputs.perkeep-src.dirtyShortRev or "unknown";

      perkeep = pkgs.buildGoModule {
        pname = "perkeep";
        version = "0.12-typh-${rev}";

        src = inputs.perkeep-src;

        # Keep the bundled JSON implementation: its Go 1.27 aliases are incompatible.
        GOEXPERIMENT = "nojsonv2";

        vendorHash = "sha256-x+5fgBo1KrY63FTGfxHdvUf0Zi26sgMM1ptKeERqy8s=";

        ldflags = [
          "-s"
          "-w"
          "-X perkeep.org/pkg/buildinfo.GitInfo=${rev}"
        ];

        subPackages = [
          "server/perkeepd"
          "cmd/pk"
          "cmd/pk-get"
          "cmd/pk-put"
          "cmd/pk-mount"
        ];

        # Upstream's tests want network and a FUSE device.
        doCheck = false;

        meta.mainProgram = "perkeepd";
      };

      # Run a self-contained Perkeep store against a state directory without
      # hardcoding a port or relying on a system service. In command mode
      # (`-- <cmd...>`), reuses an already-running server recorded in
      # `$state/config/client-config.json` when reachable, or starts a fresh
      # perkeepd on a free loopback port and stops it on exit.
      perkeep-local = pkgs.writeShellApplication {
        name = "perkeep-local";
        runtimeInputs = [
          perkeep
          pkgs.coreutils
          pkgs.curl
          pkgs.jq
          pkgs.python3
        ];
        text = ''
          state="''${PERKEEP_LOCAL_STATE:-.perkeep}"
          listen=""

          usage() {
            cat >&2 <<'EOF'
          usage: perkeep-local [--state DIR] [--listen ADDR] [-- <command> [args...]]

          Start a self-contained Perkeep store in DIR (default: $PERKEEP_LOCAL_STATE or .perkeep)
          on ADDR (default: free 127.0.0.1 port) and write DIR/config/client-config.json.

          With `-- <command>`, reuses a live Perkeep server already referenced by
          DIR/config/client-config.json if it answers; otherwise starts perkeepd for the
          duration of the command and stops it on exit.
          EOF
          }

          while [ $# -gt 0 ]; do
            case "$1" in
              --state)
                state="$2"
                shift 2
                ;;
              --listen)
                listen="$2"
                shift 2
                ;;
              -h|--help)
                usage
                exit 0
                ;;
              --)
                shift
                break
                ;;
              *)
                echo "perkeep-local: unexpected argument: $1" >&2
                usage
                exit 2
                ;;
            esac
          done

          state="$(realpath -m "$state")"
          export PERKEEP_STATE="$state"
          export CAMLI_CONFIG_DIR="$state/config"
          export CAMLI_VAR_DIR="$state/var"
          export PERKEEP_CACHE_DIR="$state/cache"

          is_perkeep() {
            curl -sf -H 'Accept: text/x-camli-configuration' "$1/" \
              | jq -e '.blobRoot' >/dev/null 2>&1
          }

          client_config="$CAMLI_CONFIG_DIR/client-config.json"

          # In command mode, reuse a live server already configured for this state dir
          # (e.g., a NixOS perkeepd-<name> service or a foreground perkeep-local).
          if [ $# -gt 0 ] && [ -z "$listen" ] && [ -r "$client_config" ]; then
            existing="$(jq -r '
              .servers // {}
              | to_entries
              | (map(select(.value.default == true)) + .)
              | .[0].value.server // empty
            ' "$client_config")"
            if [ -n "$existing" ] && is_perkeep "$existing"; then
              export PK_SERVER="$existing"
              exec "$@"
            fi
          fi

          if [ -z "$listen" ]; then
            port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
            listen="127.0.0.1:$port"
          fi

          mkdir -p "$CAMLI_CONFIG_DIR" "$CAMLI_VAR_DIR" "$PERKEEP_CACHE_DIR"
          log="$state/perkeepd.log"

          perkeepd -listen "$listen" -openbrowser=false >"$log" 2>&1 &
          pid=$!

          cleanup() {
            if kill -0 "$pid" 2>/dev/null; then
              kill "$pid" 2>/dev/null || true
              wait "$pid" 2>/dev/null || true
            fi
          }
          trap cleanup EXIT INT TERM

          ready=0
          for _ in $(seq 120); do
            if ! kill -0 "$pid" 2>/dev/null; then
              echo "perkeep-local: perkeepd exited early; log:" >&2
              tail -n 40 "$log" >&2
              exit 1
            fi
            if is_perkeep "http://$listen"; then
              ready=1
              break
            fi
            sleep 0.25
          done

          if [ "$ready" -ne 1 ]; then
            echo "perkeep-local: perkeepd did not become ready on $listen; log:" >&2
            tail -n 40 "$log" >&2
            exit 1
          fi

          tmp_client="$CAMLI_CONFIG_DIR/client-config.json.tmp.$$"
          jq --arg server "http://$listen" '{
            servers: { local: { server: $server, default: true, auth: "localhost" } },
            identity: .identity,
            identitySecretRing: .identitySecretRing
          }' "$CAMLI_CONFIG_DIR/server-config.json" > "$tmp_client"
          mv "$tmp_client" "$client_config"

          export PERKEEP_LISTEN="$listen"
          export PK_SERVER="http://$listen"

          if [ $# -gt 0 ]; then
            status=0
            "$@" || status=$?
            exit "$status"
          fi

          printf 'PERKEEP_STATE=%s\nCAMLI_CONFIG_DIR=%s\nPK_SERVER=%s\n' \
            "$PERKEEP_STATE" "$CAMLI_CONFIG_DIR" "$PK_SERVER" >&2
          wait "$pid"
        '';
      };
    in
    {
      packages = {
        inherit perkeep perkeep-local;
        default = pkgs.symlinkJoin {
          name = "perkeep-${perkeep.version}";
          paths = [
            perkeep
            perkeep-local
          ];
          meta.mainProgram = "perkeepd";
        };
      };
    };
}
