{ inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      rev = inputs.perkeep-src.shortRev or inputs.perkeep-src.dirtyShortRev or "unknown";
    in
    {
      packages.default = pkgs.buildGoModule {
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
    };
}
