# my.printing: who finds a print queue, and who prints to it.
{ self, lib, ... }:
let
  queue = "office";

  printing = {
    enable = true;
    printers.${queue} = {
      uri = "socket://192.0.2.10:9100";
      model = "pxlmono.ppd";
    };
  };

  cupsClient =
    { pkgs, ... }:
    {
      environment.systemPackages = [ pkgs.cups ];
    };
in
{
  name = "printing";

  nodes = {
    server = {
      imports = [ self.nixosModules.printing ];
      virtualisation.vlans = [
        1
        2
      ];
      my.printing = printing // {
        shareWith = [
          "192.168.1.0/24"
          "[2001:db8:1::]/64"
        ];
      };
    };

    private = {
      imports = [ self.nixosModules.printing ];
      my.printing = printing;
    };

    client = {
      imports = [ cupsClient ];
      services.avahi.enable = true;
    };

    stranger = {
      imports = [ cupsClient ];
      virtualisation.vlans = [ 2 ];
    };
  };

  testScript =
    { nodes, ... }:
    let
      serverForStranger = (lib.head nodes.server.networking.interfaces.eth2.ipv4.addresses).address;
    in
    ''
      start_all()
      server.wait_for_unit("cups.service")
      private.wait_for_unit("cups.service")
      server.wait_until_succeeds("lpstat -a | grep -F '${queue} accepting requests'")
      private.wait_until_succeeds("lpstat -a | grep -F '${queue} accepting requests'")
      client.wait_for_unit("avahi-daemon.service")

      airprint = "avahi-browse --terminate --resolve _universal._sub._ipp._tcp"

      with subtest("a named network finds the queue as an AirPrint printer"):
          client.wait_until_succeeds(f"{airprint} | grep -F 'rp=printers/${queue}'", timeout=300)
          found = client.succeed(airprint)
          assert "URF=" in found, found

      with subtest("a named network prints to the queue, over IPv4 and IPv6"):
          client.succeed(
              "lp -h ${nodes.server.networking.primaryIPAddress} -d ${queue} /etc/hostname",
              "lp -h '[${nodes.server.networking.primaryIPv6Address}]' -d ${queue} /etc/hostname",
          )
          server.wait_until_succeeds("lpstat -W not-completed -o ${queue} | grep -F '${queue}-2'")

      with subtest("a network that is not named reaches CUPS and is refused"):
          stranger.wait_for_unit("multi-user.target")
          stranger.succeed("nc -z -w 5 ${serverForStranger} 631")
          status, out = stranger.execute("lp -h ${serverForStranger} -d ${queue} /etc/hostname 2>&1")
          assert status != 0, out
          jobs = server.succeed("lpstat -W all -o ${queue}")
          assert "${queue}-3" not in jobs, jobs

      with subtest("without shareWith, the queue is neither found nor reached"):
          found = client.succeed("avahi-browse --terminate --resolve _ipp._tcp")
          assert "private" not in found, found
          client.fail("nc -z -w 5 private 631")
    '';
}
