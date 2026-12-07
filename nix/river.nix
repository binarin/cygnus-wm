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
      zigPackageUrls = [
        "https://github.com/ifreund/zig-pixman/archive/refs/tags/v0.3.0.tar.gz"
        "https://github.com/ifreund/zig-pixman/archive/refs/tags/v0.4.0.tar.gz"
        "https://github.com/ifreund/zig-wayland/archive/refs/tags/v0.7.0.tar.gz"
        "https://github.com/swaywm/zig-wlroots/archive/refs/tags/v0.20.3.tar.gz"
        "https://github.com/ifreund/zig-xkbcommon/archive/refs/tags/v0.5.0.tar.gz"
      ];
    in
    {
      packages.river = pkgs.river.overrideAttrs (
        finalAttrs: _: {
          version = "${zonVersion}-${builtins.substring 0 7 src.rev}";
          inherit src;
          # river's zig packages and their own dependencies, fetched one by
          # one: the dependencies' build.zig.zon files also name codeberg.
          # Bumping river-src may change this list.
          zigDeps =
            pkgs.runCommand "${finalAttrs.pname}-${finalAttrs.version}-zig-deps"
              {
                nativeBuildInputs = [ pkgs.zig_0_17 ];
                outputHashMode = "recursive";
                outputHash = "sha256-m9qXQPqrZzw7N0VjfCFJ3PZKbb3udzR0r8Xys4YEGL4=";
              }
              ''
                export ZIG_GLOBAL_CACHE_DIR=$(mktemp -d)
                # zig fetch keeps a GitHub archive's top-level directory in
                # the cached package, which zig build then rejects; fetch
                # each archive, then refetch its unpacked directory.
                for url in ${toString zigPackageUrls}; do
                  name=$(zig fetch "$url")
                  unpacked=$(mktemp -d)
                  tar -xzf "$ZIG_GLOBAL_CACHE_DIR/p/$name.tar.gz" -C "$unpacked"
                  rm "$ZIG_GLOBAL_CACHE_DIR/p/$name.tar.gz"
                  refetched=$(zig fetch "$unpacked"/"$name"/*/)
                  if [ "$refetched" != "$name" ]; then
                    echo "$url: $refetched after unpacking, $name before" >&2
                    exit 1
                  fi
                done
                mv $ZIG_GLOBAL_CACHE_DIR/p $out
              '';
          # river -version prints the build.zig.zon version, not this one.
          doInstallCheck = false;
        }
      );
    };
}
