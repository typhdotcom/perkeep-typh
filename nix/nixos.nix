# NixOS module: perkeepd as a user service, its store in the user's
# $XDG_STATE_HOME/perkeep, the pk tools pointed at it in every session, and
# pk-mount services projecting roots of it as directories. Further named
# stores run beside it, each in $XDG_STATE_HOME/perkeep-<name>.
{ self, ... }:
{
  flake.nixosModules.default =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.perkeep;
      # The layout tasks.nu gives a private store, so a store moves between
      # the two by moving the directory.
      layout = state: listen: {
        PERKEEP_STATE = state;
        PERKEEP_LISTEN = listen;
        CAMLI_CONFIG_DIR = "${state}/config";
        CAMLI_VAR_DIR = "${state}/var";
        PERKEEP_CACHE_DIR = "${state}/cache";
      };

      # Waits for the server, then points the pk tools at it as the identity
      # its first run made, unless a client config exists.
      clientConfig = pkgs.writeShellApplication {
        name = "perkeep-client-config";
        runtimeInputs = [
          pkgs.curl
          pkgs.jq
        ];
        text = ''
          for _ in $(seq 120); do
            curl -sf -o /dev/null "http://$PERKEEP_LISTEN/" && break
            sleep 0.5
          done
          client="$CAMLI_CONFIG_DIR/client-config.json"
          [ -e "$client" ] && exit 0
          jq --arg server "http://$PERKEEP_LISTEN" '{
            servers: { local: { server: $server, default: true, auth: "localhost" } },
            identity: .identity,
            identitySecretRing: .identitySecretRing
          }' "$CAMLI_CONFIG_DIR/server-config.json" > "$client"
        '';
      };

      # An instance's config, rewritten on every start, signing as the default
      # store's identity.
      instanceConfig = pkgs.writeShellApplication {
        name = "perkeep-instance-config";
        runtimeInputs = [ pkgs.jq ];
        text = ''
          mkdir -p "$CAMLI_CONFIG_DIR" "$CAMLI_VAR_DIR"
          jq --arg listen "$PERKEEP_LISTEN" --arg var "$CAMLI_VAR_DIR" \
            --argjson packBlobs "$PERKEEP_PACK_BLOBS" '{
              auth: "localhost",
              listen: $listen,
              identity: .identity,
              identitySecretRing: .identitySecretRing,
              blobPath: ($var + "/blobs"),
              packBlobs: $packBlobs,
              levelDB: ($var + "/index.leveldb")
            }' "$PERKEEP_IDENTITY_CONFIG" > "$CAMLI_CONFIG_DIR/server-config.json"
        '';
      };
    in
    {
      options.services.perkeep = {
        enable = lib.mkEnableOption "perkeepd for each user session, from this fork";

        package = lib.mkOption {
          type = lib.types.package;
          default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
          defaultText = lib.literalExpression "perkeep-typh.packages.\${system}.default";
        };

        listen = lib.mkOption {
          type = lib.types.str;
          default = "localhost:3179";
          description = "Address perkeepd listens on, and the pk tools reach it at.";
        };

        instances = lib.mkOption {
          default = { };
          description = ''
            Further stores, each run by a `perkeepd-<name>` user service with
            its state in `$XDG_STATE_HOME/perkeep-<name>`, signing as the
            default store's identity. Point the pk tools at one by setting the
            session variables to its layout.
          '';
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                listen = lib.mkOption {
                  type = lib.types.str;
                  example = "localhost:3180";
                  description = "Address this store's perkeepd listens on.";
                };
                packBlobs = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                  description = "Append blobs to diskpacked pack files rather than a file each, for stores of many small blobs.";
                };
              };
            }
          );
        };

        mounts = lib.mkOption {
          default = { };
          description = ''
            Roots of the store mounted as directories, each by a pk-mount user
            service named after it, `pk-mount-<name>`.
          '';
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                path = lib.mkOption {
                  type = lib.types.str;
                  example = "%h/Perkeep";
                  description = "Mount point; systemd specifiers expand.";
                };
                root = lib.mkOption {
                  type = lib.types.str;
                  description = "What to mount: a root's name (its camliRoot), or a blobref.";
                };
              };
            }
          );
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
        environment.sessionVariables =
          layout "$HOME/.local/state/perkeep" cfg.listen
          // lib.mapAttrs' (
            name: _:
            let
              var = builtins.replaceStrings [ "-" ] [ "_" ] (lib.toUpper name);
            in
            lib.nameValuePair "PERKEEP_${var}_STATE" "$HOME/.local/state/perkeep-${name}"
          ) cfg.instances;

        systemd.user.services = {
          perkeepd = {
            description = "Perkeep server";
            wantedBy = [ "default.target" ];
            environment = layout "%S/perkeep" cfg.listen;
            serviceConfig = {
              # The first run writes the config and a fresh identity.
              ExecStart = "${lib.getExe cfg.package} -listen ${cfg.listen} -openbrowser=false";
              # Active once it answers, with the pk tools configured.
              ExecStartPost = lib.getExe clientConfig;
              StateDirectory = "perkeep";
              StateDirectoryMode = "0700";
              Restart = "on-failure";
              RestartSec = 2;
            };
          };
        }
        // lib.mapAttrs' (
          name: instance:
          lib.nameValuePair "perkeepd-${name}" {
            description = "Perkeep server ${name}";
            wantedBy = [ "default.target" ];
            # Its config takes the default store's identity.
            wants = [ "perkeepd.service" ];
            after = [ "perkeepd.service" ];
            environment = layout "%S/perkeep-${name}" instance.listen // {
              PERKEEP_IDENTITY_CONFIG = "%S/perkeep/config/server-config.json";
              PERKEEP_PACK_BLOBS = lib.boolToString instance.packBlobs;
            };
            serviceConfig = {
              ExecStartPre = lib.getExe instanceConfig;
              ExecStart = "${lib.getExe cfg.package} -listen ${instance.listen} -openbrowser=false";
              ExecStartPost = lib.getExe clientConfig;
              StateDirectory = "perkeep-${name}";
              StateDirectoryMode = "0700";
              Restart = "on-failure";
              RestartSec = 2;
            };
          }
        ) cfg.instances
        // lib.mapAttrs' (
          name: mount:
          lib.nameValuePair "pk-mount-${name}" {
            description = "Perkeep root ${mount.root} at ${mount.path}";
            wantedBy = [ "default.target" ];
            bindsTo = [ "perkeepd.service" ];
            after = [ "perkeepd.service" ];
            # fusermount3, setuid.
            path = [ "/run/wrappers" ];
            environment = layout "%S/perkeep" cfg.listen;
            serviceConfig = {
              ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${mount.path}";
              ExecStart = "${cfg.package}/bin/pk-mount ${mount.path} ${mount.root}";
              # A mount that died leaves the point failing every access until
              # it is unmounted.
              ExecStopPost = "-/run/wrappers/bin/fusermount3 -uz ${mount.path}";
              Restart = "on-failure";
              RestartSec = 2;
            };
          }
        ) cfg.mounts;
      };
    };
}
