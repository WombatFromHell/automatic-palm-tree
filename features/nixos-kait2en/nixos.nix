# KaiT2en: T2 Mac support (kernel, out-of-tree modules, bridgeOS services).
#
# House shape — options.features.kait2en.* + `config = lib.mkMerge [ (mkIf ...) ... ]`. Defaults
# assume a MacBookPro16,2 (Ice Lake only, Touch Bar present), so `hardware.kait2en.gpuControl`
# stays off. # ponytail: for MacBookPro16,1 / 16,4 (dGPU) set
# `hardware.kait2en.gpuControl.mode = "hybrid"` and `amdgpuAspm = false`.
#
# Wi-Fi/BT firmware: upstream stopped packaging Apple's Broadcom blobs (18016d5 dropped
# nix/pkgs/brcm-firmware and the hardware.kait2en.firmware option with it). Install them by hand
# per their nix/FIRMWARE.md (t2linux get-apple-firmware) and add the result to hardware.firmware.
# Setup routes and why an on-disk path needs --impure everywhere: SETUP.md next to this file.
#
# Kernel pin: KaiT2en's own module defaults `hardware.kait2en.kernelPackages` to
# `pkgs.linuxPackagesFor` its patched kernel built with the *host* package set, which on our
# chilled nixpkgs gives an uncached kernel. We pin it to KaiT2en's own package set instead —
# their CI pushes that closure (the 7.3 series) to https://nix.channings.me, so the laptop
# substitutes instead of compiling it. Upstream sets
# `boot.kernelPackages = mkDefault cfg.kernelPackages` (priority 1000), which beats
# modules/defaults/nixos.nix at 1100.
{
  inputs,
  lib,
  config,
  optLib,
  pkgs,
  ...
}: let
  cfg = config.features.kait2en;
  # KaiT2en's locked nixpkgs, not our chilled one: the rev their CI builds and pushes to the
  # cache. One instance serves the kernel and the module set.
  kait2enPkgs = import inputs.kait2en.inputs.nixpkgs {
    system = pkgs.stdenv.hostPlatform.system;
  };
  kait2enLib = inputs.kait2en.lib.${pkgs.stdenv.hostPlatform.system};
  inherit (kait2enLib) kait2enKernel;
in {
  # The model-agnostic baseline (boot params, cdc_mbim blacklist, redistributable firmware,
  # PipeWire + rtkit). `nixosProfiles.macbookpro16-2` does not exist upstream yet — profiles
  # are listed by hand in its flake.nix — so the baseline is imported and the model knobs are
  # set here. Swap this for that profile once upstream adds it.
  imports = [(inputs.kait2en.outPath + "/nix/profiles/default.nix")];

  options.features.kait2en = {
    enable =
      lib.mkEnableOption "KaiT2en support for a T2 Mac (kernel, modules, services)"
      // {
        default = true;
      };
    model = optLib.strOpt "Model key for services.t2bce-audio-dsp.model (e.g. 16_2, 16_1, 9_1)." "16_2";
  };

  config = lib.mkMerge [
    # Gate 1: name the cache this feature pulls from. modules/caches.nix writes the url and key
    # into /etc/nix/nix.conf, and `flakeCache.ready` is what the gate below reads. bootstrap.sh
    # hands the same urls+keys to the build daemon through NIX_CONFIG, so the first deploy
    # substitutes instead of compiling the kernel locally.
    (lib.mkIf cfg.enable {
      flakeCache.required.kait2en = true;
    })
    # Gate 2: the patched kernel, its modules and the T2 services only once the cache is declared.
    # The switch that ships the key builds locally (`fallback = true`); the next one substitutes.
    (lib.mkIf (cfg.enable && config.flakeCache.ready) {
      hardware.kait2en = {
        enable = true;
        # Generic installer branch (scripts/fedora/install-kernel-args.sh): amdgpu.aspm=1,
        # pcie_aspm=force. 16,1's ASPM-off is a Navi 14 quirk; 16,2 has no AMD GPU.
        amdgpuAspm = true;
        pcieAspm = "force";
        # Built with KaiT2en's own nixpkgs so the closure is the one their CI pushed to the
        # cache; our chilled rev would produce uncached hashes and build locally instead.
        kernelPackages = lib.mkDefault (kait2enPkgs.linuxPackagesFor kait2enKernel);
        # `kernelModulesFor` returns an attrset; the option wants the derivations.
        modulePackages = lib.filter lib.isDerivation (lib.attrValues (kait2enLib.kernelModulesFor kait2enKernel));
        # Upstream installs the patched Broadcom wireless series on every T2 Mac; it carries
        # the S3 resume fixes kait2en-suspend no longer performs itself, and kait2en-suspend
        # warns (a failed assertion here) without it. Built with KaiT2en's nixpkgs for the
        # same cache-hit reason as the kernel; the blobs it needs are manual (FIRMWARE.md).
        wireless = {
          enable = true;
          package = kait2enPkgs.callPackage "${inputs.kait2en.outPath}/nix/pkgs/wireless" {
            kernel = kait2enKernel;
          };
        };
      };

      # Group membership through the house namespace (modules/defaults/nixos.nix merges
      # extraGroups into isAdmin users); KaiT2en's service module creates the group itself.
      extraGroups.kait2en = lib.mkIf config.services.t2-touchbar.enable ["kait2en-touchbar"];

      # One graph per model, so `model` is a knob rather than a hard-coded string.
      services = {
        t2-touchbar.enable = true;
        kait2en-suspend.enable = true;
        kait2en-rtc-sync.enable = true;
        t2-services.enable = true;
        t2-ave.enable = true;
        t2-touchid.enable = true;
        t2-fan-control.enable = true;
        t2-smc-control.enable = true;
        t2-power-explorer.enable = true;
        t2-power-tune.enable = true;
        t2-zone-power.enable = true;
        t2-force-click.enable = true;
        t2-journal.enable = true;
        t2bce-audio-dsp = {
          enable = true;
          inherit (cfg) model;
        };
      };
    })
  ];
}
