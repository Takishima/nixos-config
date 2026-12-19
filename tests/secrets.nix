# my.secrets, and the modules gating on it: fixtures/secrets.yaml is encrypted
# to nixpkgs' test SSH key, standing in for the host key, and holds
#   password_hash/alice: yescrypt of "sesame"
#   password_hash/root: yescrypt of "open-sesame-root"
#   password_hash/carol: yescrypt of "carol" (for hardened.nix)
#   wifi/home: correct-horse-battery
#   wireguard/private_key, wireguard/psk/phone: nixpkgs' test keys
#   wireguard/endpoint: vpn.example.org (for wireguard.nix)
#   healthchecks/url: http://monitor:8000/ping/snakeoil (for healthchecks-io.nix)
#   homebridge/password_hash: homebridge-password-hash of "open-sesame-bridge" (for homebridge.nix)
#   homebridge/pin: 482-91-537 (for homebridge.nix)
# and nothing for bob.
{
  self,
  checkPassword,
  fixtureSecrets,
  lib,
  ...
}:
let
  wifiPassword = "correct-horse-battery";
in
{
  name = "secrets";

  nodes.machine = {
    imports = [
      self.nixosModules.users
      self.nixosModules.wifi
    ];

    users.users = {
      alice.isNormalUser = true;
      bob.isNormalUser = true;
    };

    my = {
      secrets = fixtureSecrets;
      wifi.networks = {
        home.ssid = "HomeNet";
        # No password in the sops file: no profile.
        cafe.ssid = "Cafe";
      };
    };

    networking.networkmanager.enable = true;
  };

  testScript =
    { nodes, ... }:
    let
      inherit (nodes.machine.my.secrets) has;
      expected = {
        "password_hash/alice" = true;
        "password_hash/bob" = false;
        "password_hash" = false;
        "wifi/home" = true;
        "wifi/cafe" = false;
        # A key with nested keys but no value of its own.
        "wifi" = false;
        "nope" = false;
      };
      wrong = lib.filterAttrs (key: value: has key != value) expected;
    in
    assert lib.assertMsg (
      wrong == { }
    ) "my.secrets.has is wrong for: ${toString (lib.attrNames wrong)}";
    ''
      machine.wait_for_unit("multi-user.target")

      with subtest("a user's password comes from the sops file"):
          shadow = machine.succeed("getent shadow alice").split(":")[1]
          assert shadow.startswith("$y$"), shadow
          assert shadow == machine.succeed("cat /run/secrets-for-users/password_hash/alice").strip()
          machine.succeed(f"${checkPassword} sesame '{shadow}'")
          machine.fail(f"${checkPassword} changeme '{shadow}'")

      with subtest("a user without one gets the initial password"):
          shadow = machine.succeed("getent shadow bob").split(":")[1]
          machine.succeed(f"${checkPassword} changeme '{shadow}'")
          machine.fail("test -e /run/secrets-for-users/password_hash/bob")

      with subtest("only the network with a password gets a profile"):
          machine.wait_until_succeeds("nmcli -g NAME connection show | grep -qx HomeNet")
          profiles = machine.succeed("nmcli -g NAME connection show").splitlines()
          assert "HomeNet" in profiles and "Cafe" not in profiles, profiles
          psk = machine.succeed(
              "nmcli -s -g 802-11-wireless-security.psk connection show HomeNet"
          ).strip()
          assert psk == "${wifiPassword}", psk

      with subtest("sops-host decrypts with the SSH key"):
          out = machine.succeed(
              """sops-host decrypt --extract '["wifi"]["home"]' ${fixtureSecrets.file}"""
          ).strip()
          assert out == "${wifiPassword}", out

      with subtest("a switch stops before activation when a secret does not decrypt"):
          check = "${nodes.machine.system.preSwitchChecksScript} /run/current-system switch"
          machine.succeed(check)
          key = "${nodes.machine.my.secrets.sshKeyPath}"
          machine.succeed(f"mount --bind /dev/null {key}")
          status, out = machine.execute(f"{check} 2>&1")
          machine.succeed(f"umount {key}")
          assert status != 0 and "sopsDecrypt" in out, out
    '';
}
