# river built from the river-src input (upstream main): pkgs.river with
# that source and its zig dependencies. Bumping river-src usually changes
# zigDeps; set the hash to lib.fakeHash and take the one the build reports.
{ inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      src = inputs.river-src;
      # The version river's build.zig.zon declares, such as 0.6.0-dev.
      zonVersion = builtins.head (
        builtins.match ''.*[.]version = "([^"]+)".*'' (builtins.readFile "${src}/build.zig.zon")
      );
    in
    {
      packages.river = pkgs.river.overrideAttrs (
        finalAttrs: _: {
          version = "${zonVersion}-${builtins.substring 0 7 src.rev}";
          inherit src;
          zigDeps = pkgs.zig_0_17.fetchDeps {
            inherit (finalAttrs) src pname version;
            fetchAll = true;
            hash = "sha256-m9qXQPqrZzw7N0VjfCFJ3PZKbb3udzR0r8Xys4YEGL4=";
          };
          # river -version prints the build.zig.zon version, not this one.
          doInstallCheck = false;
        }
      );
    };
}
