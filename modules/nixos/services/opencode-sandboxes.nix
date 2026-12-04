{ config, lib, pkgs, inputs, userName, ... }:

# Checkpoints do not belong in the user's normal clones, and putting every
# worktree in the existing agent VM would let one agent read all the others.
# These on-demand slots each mount only one worktree's persistent state. The
# receiver stops virtiofsd before reassigning a slot because it retains an open
# directory descriptor even after its source symlink changes.
let
  cfg = config.agentVm.worktrees;
  state = "/var/lib/opencode-sandboxes";
  slots = lib.range 1 cfg.slots;
  name = slot: "opencode-${toString slot}";
  tap = slot: "vm-oc${toString slot}";
  mac = slot: "02:00:00:01:01:0${toString slot}";
  host = slot: "10.101.${toString slot}.1";
  guest = slot: "10.101.${toString slot}.2";
  privateNetworks = [ "0.0.0.0/8" "10.0.0.0/8" "100.64.0.0/10" "127.0.0.0/8" "169.254.0.0/16" "172.16.0.0/12" "192.168.0.0/16" "224.0.0.0/4" "240.0.0.0/4" ];
  units = lib.concatMap (slot: [ "microvm@${name slot}.service" "microvm-virtiofsd@${name slot}.service" ]) slots;
in
{
  imports = [ inputs.microvm.nixosModules.host ];

  options.agentVm.worktrees = {
    enable = lib.mkEnableOption "separate on-demand OpenCode worktree microVMs";
    slots = lib.mkOption {
      type = lib.types.ints.between 1 8;
      default = 2;
      description = "Maximum concurrently running worktree microVMs. Stopped worktrees retain their own state.";
    };
    memory = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2048;
      description = "Memory in MiB per running worktree microVM.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = config.agentVm.enable;
      message = "OpenCode worktree VMs need agentVm's host-side provider key proxies.";
    }];

    environment.systemPackages = [ pkgs.opencode-remote ];
    environment.etc."opencode-sandboxes.json".text = builtins.toJSON {
      stateDirectory = state;
      inherit (cfg) slots;
    };

    systemd.tmpfiles.rules = [
      "d ${state} 0700 ${userName} users -"
      "d ${state}/slots 0700 ${userName} users -"
    ] ++ map (slot: "d ${state}/slots/${toString slot} 0700 ${userName} users -") slots;

    # This grants control of these VM units only, not arbitrary system services
    # or a general passwordless sudo command. Checkpoint uploads need no grant.
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (subject.user === ${builtins.toJSON userName}
          && action.id === "org.freedesktop.systemd1.manage-units"
          && ${builtins.toJSON units}.indexOf(action.lookup("unit")) !== -1
          && ["start", "stop"].indexOf(action.lookup("verb")) !== -1) {
          return polkit.Result.YES;
        }
      });
    '';

    microvm.vms = lib.listToAttrs (map (slot: lib.nameValuePair (name slot) {
      autostart = false;
      config = { ... }: {
        system.stateVersion = config.system.stateVersion;
        networking.hostName = name slot;
        microvm = {
          hypervisor = "cloud-hypervisor";
          vcpu = 2;
          mem = cfg.memory;
          # Upstream hardcodes the tap owner to microvm. This runner instead
          # uses the host user so it can open that worktree's private disks.
          binScripts.tap-up = lib.mkForce ''
            set -euo pipefail
            if [ -e /sys/class/net/${tap slot} ]; then
              ${pkgs.iproute2}/bin/ip link delete ${tap slot}
            fi
            ${pkgs.iproute2}/bin/ip tuntap add name ${tap slot} mode tap user ${lib.escapeShellArg userName} vnet_hdr multi_queue
            ${pkgs.iproute2}/bin/ip link set ${tap slot} up
          '';
          interfaces = [{
            type = "tap";
            id = tap slot;
            mac = mac slot;
          }];
          shares = [
            { proto = "virtiofs"; tag = "ro-store"; source = "/nix/store"; mountPoint = "/nix/.ro-store"; readOnly = true; }
            { proto = "virtiofs"; tag = "workspace"; source = "${state}/slots/${toString slot}/workspace"; mountPoint = "/workspace"; }
            { proto = "virtiofs"; tag = "opencode"; source = "${state}/slots/${toString slot}/opencode"; mountPoint = "/var/lib/opencode"; }
            { proto = "virtiofs"; tag = "checkpoint"; source = "${state}/slots/${toString slot}/checkpoint"; mountPoint = "/checkpoint"; readOnly = true; }
            { proto = "virtiofs"; tag = "repository"; source = "${state}/slots/${toString slot}/repository"; mountPoint = "/repository"; readOnly = true; }
          ];
          writableStoreOverlay = "/nix/.rw-store";
          volumes = [
            { image = "${state}/slots/${toString slot}/store.img"; mountPoint = "/nix/.rw-store"; size = 8192; }
            { image = "${state}/slots/${toString slot}/nix-var.img"; mountPoint = "/nix/var"; size = 1024; }
          ];
        };

        # Keeping only the store overlay loses Nix's validity database on every
        # reboot, leaving cached derivations present but unregistered.
        fileSystems."/nix/var".neededForBoot = true;

        networking = {
          enableIPv6 = false;
          useNetworkd = true;
          firewall.allowedTCPPorts = [ 4096 ];
        };
        systemd.network.networks."10-uplink" = {
          matchConfig.MACAddress = mac slot;
          address = [ "${guest slot}/32" ];
          routes = [
            { Destination = "${host slot}/32"; GatewayOnLink = true; }
            { Destination = "0.0.0.0/0"; Gateway = host slot; GatewayOnLink = true; }
          ];
          networkConfig.DNS = [ "9.9.9.9" "149.112.112.112" ];
        };

        users.users.agent = {
          isNormalUser = true;
          uid = 1000;
          home = "/var/lib/opencode/home";
          createHome = false;
          extraGroups = [ "wheel" ];
        };
        security.sudo.wheelNeedsPassword = false;
        nix = {
          package = pkgs.lix;
          settings.experimental-features = [ "nix-command" "flakes" ];
          registry.nixpkgs.flake = inputs.nixpkgs;
          nixPath = [ "nixpkgs=${inputs.nixpkgs}" ];
        };
        environment.systemPackages = with pkgs; [ opencode git jq ripgrep fd gnumake devenv direnv nodejs pnpm worktrunk ];
        programs.direnv.enable = true;
        environment.etc."opencode/opencode.json".text = builtins.toJSON {
          "$schema" = "https://opencode.ai/config.json";
          model = "openai/gpt-6.1-sol-pro";
          instructions = [ "CLAUDE.md" ];
          permissions = [{ action = "*"; resource = "*"; effect = "allow"; }];
          providers = {
            anthropic.settings = { baseURL = "http://${host slot}:8401/v1"; apiKey = "supplied-by-host"; };
            openai.settings = { baseURL = "http://${host slot}:8402/v1"; apiKey = "supplied-by-host"; };
          };
          plugins = [{ package = "@madsoftwaredev/opencode-direnv@0.1.2"; }];
        };
        systemd.tmpfiles.rules = [ "d /var/lib/opencode/home 0700 agent users -" ];

        systemd.services.opencode-checkout = {
          requiredBy = [ "opencode.service" ];
          before = [ "opencode.service" ];
          path = with pkgs; [ git jq coreutils ];
          script = ''
            set -eu
            if [ ! -e /var/lib/opencode/initialized ]; then
              id=$(jq -er .id /checkpoint/metadata.json)
              branch=$(jq -er .branch /checkpoint/metadata.json)
              head=$(jq -er .head /checkpoint/metadata.json)
              snapshot=$(jq -er .snapshot /checkpoint/metadata.json)
              git init .
              git fetch --no-tags /repository "$snapshot:refs/opencode-remote/source"
              test "$(git rev-parse refs/opencode-remote/source)" = "$snapshot"
              test "$(git rev-parse "$snapshot^")" = "$head"
              git checkout -B "$branch" "$head"
              git restore --source="$snapshot" --worktree -- :/
              git config user.name "$(git show -s --format=%an "$snapshot")"
              git config user.email "$(git show -s --format=%ae "$snapshot")"
              touch /var/lib/opencode/initialized
            fi
          '';
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "agent";
            WorkingDirectory = "/workspace";
          };
        };
        systemd.services.opencode = {
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          path = [ "/run/current-system/sw" "/run/wrappers" ];
          script = ''
            export OPENCODE_PASSWORD="$(cat /var/lib/opencode/password)"
            exec ${pkgs.opencode}/bin/opencode serve --hostname ${guest slot} --port 4096
          '';
          serviceConfig = {
            User = "agent";
            WorkingDirectory = "/workspace";
            Environment = [ "HOME=/var/lib/opencode/home" ];
            Restart = "on-failure";
            RestartSec = 5;
          };
        };
      };
    }) slots);

    systemd.services = lib.listToAttrs (map (slot: lib.nameValuePair "microvm@${name slot}" {
      wants = [ "agent-vm-key-proxy.service" ];
      after = [ "agent-vm-key-proxy.service" ];
      serviceConfig = {
        User = lib.mkForce userName;
        Group = lib.mkForce "users";
        SupplementaryGroups = [ "kvm" ];
      };
    }) slots);

    systemd.network.networks = lib.listToAttrs (map (slot: lib.nameValuePair "30-${tap slot}" {
      matchConfig.Name = tap slot;
      address = [ "${host slot}/32" ];
      routes = [{ Destination = "${guest slot}/32"; }];
      linkConfig.RequiredForOnline = "no";
      networkConfig = { LinkLocalAddressing = "no"; IPv6AcceptRA = false; };
    }) slots);
    networking.nat.internalIPs = map (slot: "${guest slot}/32") slots;

    # Global allowedTCPPorts also apply on tap interfaces. Interface-specific
    # allowed ports alone would still expose the host's SSH, HTTP and HTTPS.
    # Match ingress interfaces rather than trusting a guest's source address.
    networking.firewall.extraCommands = lib.mkAfter ''
      iptables -N opencode-input 2>/dev/null || iptables -F opencode-input
      ${lib.concatMapStrings (slot: ''
        iptables -A opencode-input -i ${tap slot} -s ${guest slot} -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
        iptables -A opencode-input -i ${tap slot} -s ${guest slot} -d ${host slot} -p tcp -m multiport --dports 8401,8402 -j ACCEPT
      '') slots}
      iptables -A opencode-input -i vm-oc+ -j REJECT
      iptables -D INPUT -j opencode-input 2>/dev/null || true
      iptables -I INPUT 1 -j opencode-input

      iptables -N opencode-forward 2>/dev/null || iptables -F opencode-forward
      ${lib.concatMapStrings (network: ''
        iptables -A opencode-forward -i vm-oc+ -d ${network} -j REJECT
      '') privateNetworks}
      ${lib.concatMapStrings (slot: ''
        iptables -A opencode-forward -i ${tap slot} -s ${guest slot} -o ${config.agentVm.externalInterface} -j ACCEPT
        iptables -A opencode-forward -o ${tap slot} -d ${guest slot} -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
      '') slots}
      iptables -A opencode-forward -i vm-oc+ -j REJECT
      iptables -A opencode-forward -o vm-oc+ -j REJECT
      iptables -D FORWARD -j opencode-forward 2>/dev/null || true
      iptables -I FORWARD 1 -j opencode-forward

      ip6tables -N opencode-isolation 2>/dev/null || ip6tables -F opencode-isolation
      ip6tables -A opencode-isolation -i vm-oc+ -j REJECT
      for chain in INPUT FORWARD; do
        ip6tables -D "$chain" -j opencode-isolation 2>/dev/null || true
        ip6tables -I "$chain" 1 -j opencode-isolation
      done
    '';
    networking.firewall.extraStopCommands = lib.mkAfter ''
      iptables -D INPUT -j opencode-input 2>/dev/null || true
      iptables -D FORWARD -j opencode-forward 2>/dev/null || true
      for chain in INPUT FORWARD; do
        ip6tables -D "$chain" -j opencode-isolation 2>/dev/null || true
      done
    '';
  };
}
