# Build-tier guard for the shape Brave's assets migrate into (ADR-181df59203c4,
# TASK-6aa14e7e7d08): a fixed pin is a builtin:fetchurl derivation whose outputHash is the asset's
# own hash, so the asset lands in the store as a flat file and features/hm-brave/verify.sh reads it
# as a store path. Nothing is committed and nothing is fetched from the network: the deb's bytes are
# a Nix string written into the store by a trivial build, its hash is computed at eval time, and the
# signing key is generated inside this build -- the same throwaway-keypair pattern tests/brave-verify.bats
# uses. A pinned asset cannot be generated at build time, because fetchFixed's outputHash is decided
# before the build runs, which is exactly why the real migration pins committed release bytes.
#
# Ceiling: the .sha256.asc pin and a fingerprint literal beside the pin are unproven here -- the key
# is runtime, so its fingerprint cannot be an eval-time literal. Both are proven by the real pins in
# TASK-6aa14e7e7d08; tests/brave-verify.bats already covers the vendored-key refusals.
let
  s = import ./support.nix;
  inherit (s) pkgs;

  # Any bytes will do: verify.sh only hashes the deb. ASCII keeps the eval-time hash and the bytes
  # the build writes identical.
  debContent = "mock brave deb for tests/brave-pin.nix, not a real package\n";
  debHash = builtins.hashString "sha256" debContent;

  # The checksum file a release would publish: hex, two spaces, the asset name. Built at eval so its
  # own hash is known before the build, like a vendored checksum.sha256 would be.
  checksumContent = "${debHash}  brave-browser_1.100.58_amd64.deb\n";

  # passAsFile writes the string byte-for-byte; interpolating it into the shell would quote it.
  mockFile = name: content:
    pkgs.runCommand name {
      passAsFile = ["content"];
      inherit content;
    } ''
      cp "$contentPath" "$out"
    '';

  mockDeb = mockFile "brave-pin-mock-deb" debContent;
  mockChecksum = mockFile "brave-pin-mock-checksum" checksumContent;

  # fetchFixed's builder (.tack/default.nix:457-470), over a store path instead of a release URL:
  # same builder, same flat outputHashMode, same hash the lockfile would carry.
  fixedPin = name: hash: url:
    derivation {
      inherit name url;
      builder = "builtin:fetchurl";
      system = "builtin";
      outputHash = hash;
      outputHashAlgo = "sha256";
      outputHashMode = "flat";
    };

  checksum =
    fixedPin "brave-checksum" (builtins.hashString "sha256" checksumContent)
    "file://${mockChecksum}";

  # The pin's URL is the mock deb itself: proves the fetch shape carries the asset, not an archive.
  debPin = fixedPin "brave-deb" debHash "file://${mockDeb}";

  # The throwaway keypair tests/brave-verify.bats already generates, run inside this build. The
  # primary fingerprint is what verify.sh compares against, matching the bats helper.
  genKey = ''
    GNUPGHOME="$1" gpg --batch --no-tty --quiet --pinentry-mode loopback --passphrase "" \
      --gen-key <<EOF 2>/dev/null
    Key-Type: RSA
    Key-Length: 2048
    Key-Usage: sign
    Name-Real: Brave Pin Fixture
    Name-Email: checksums-release@brave.test
    EOF
    GNUPGHOME="$1" gpg --list-keys --with-colons |
      awk -F: '/^pub:/ {p = 1; next} /^sub:/ {p = 0; next} /^fpr:/ && p {print $10}' | head -n1
  '';
in
  pkgs.runCommand "brave-pin-proof" {
    buildInputs = [pkgs.gnupg];
    # genKey is passed as a file: embedding it in quotes would let its "$1" close the outer
    # quoting and be expanded by this shell instead of the child.
    passAsFile = ["genKey"];
    inherit genKey;
  } ''
    set -euo pipefail

    # flat outputHashMode: the pin IS the file, byte-for-byte.
    cmp "${debPin}" "${mockDeb}"
    cmp "${checksum}" "${mockChecksum}"

    home=$(mktemp -d)
    fp=$(bash "$genKeyPath" "$home")
    GNUPGHOME="$home" gpg --quiet --export --armor >"$home/keyring.asc"
    GNUPGHOME="$home" gpg --batch --no-tty --quiet --pinentry-mode loopback --passphrase "" \
      --armor --detach-sign --output "$home/checksum.asc" "${checksum}"

    # Positive: the pinned checksum describes the pinned deb, and the signature verifies against the
    # keyring that carries the signer -- verify.sh takes store paths, so this is the migrated wiring.
    bash ${../features/hm-brave/verify.sh} "${debPin}" "${checksum}" "$home/checksum.asc" \
      "$home/keyring.asc" "$fp"

    # Negative: the same bytes signed by that key are still refused when the fingerprint names a
    # different key -- gpg alone would accept them.
    if bash ${../features/hm-brave/verify.sh} "${debPin}" "${checksum}" "$home/checksum.asc" \
      "$home/keyring.asc" FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF; then
      echo "brave-pin: a foreign fingerprint was accepted" >&2
      exit 1
    fi

    touch "$out"
  ''
