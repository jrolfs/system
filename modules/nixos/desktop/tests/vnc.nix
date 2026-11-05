{ ... }:

{
  name = "vnc-desktop";

  nodes.machine = { pkgs, ... }: {
    imports = [ ../vnc.nix ];
    desktop.vnc = {
      enable = true;
      passwordFile = "/run/vnc-password";
    };
    systemd.defaultUnit = "multi-user.target";
    systemd.tmpfiles.rules = [ "f /run/vnc-password 0600 root root - Abcd1234" ];
    virtualisation.memorySize = 2048;
    environment.systemPackages = [
      pkgs.procps
      (pkgs.python3.withPackages (python: [ python.pycryptodome ]))
    ];

    environment.etc."vnc-test.py".text = ''
      import socket
      import struct
      import time
      from Crypto.Cipher import DES

      def read_exact(connection, size):
          data = b""
          while len(data) < size:
              chunk = connection.recv(size - len(data))
              assert chunk, "VNC connection closed unexpectedly"
              data += chunk
          return data

      def connect(password):
          connection = socket.create_connection(("127.0.0.1", 5900), timeout=15)
          assert read_exact(connection, 12) == b"RFB 003.008\n"
          connection.sendall(b"RFB 003.008\n")
          count = read_exact(connection, 1)[0]
          assert read_exact(connection, count) == b"\x02", "Only VncAuth may be offered"
          connection.sendall(b"\x02")
          challenge = read_exact(connection, 16)
          key = bytes(int(f"{byte:08b}"[::-1], 2) for byte in password)
          connection.sendall(DES.new(key, DES.MODE_ECB).encrypt(challenge))
          result = struct.unpack(">I", read_exact(connection, 4))[0]
          return connection, result

      connection, result = connect(b"wrongpwd")
      assert result != 0, "An incorrect password was accepted"
      connection.close()

      for _ in range(2):
          connection, result = connect(b"Abcd1234")
          assert result == 0, "The configured password was rejected"
          connection.sendall(b"\x01")
          width, height = struct.unpack(">HH", read_exact(connection, 4))
          assert (width, height) == (1920, 1080)
          read_exact(connection, 16)
          length = struct.unpack(">I", read_exact(connection, 4))[0]
          assert b"remote desktop" in read_exact(connection, length)

          # Raw encoding makes it possible to verify a rendered desktop without
          # injecting input or launching a viewer on a physical display.
          connection.sendall(struct.pack(">BBH", 2, 0, 1) + struct.pack(">i", 0))
          for attempt in range(30):
              connection.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, width, height))
              message, _, rectangles = struct.unpack(">BBH", read_exact(connection, 4))
              assert message == 0 and rectangles > 0
              pixels = b""
              for _ in range(rectangles):
                  _, _, rectangle_width, rectangle_height, encoding = struct.unpack(">HHHHi", read_exact(connection, 12))
                  assert encoding == 0
                  pixels += read_exact(connection, rectangle_width * rectangle_height * 4)
              if len(set(memoryview(pixels).cast("I"))) > 4:
                  break
              time.sleep(0.2)
          else:
              raise AssertionError("The desktop is blank")
          connection.close()
      print("VNC authentication, framebuffer and reconnect checks passed")
    '';
  };

  testScript = ''
    from datetime import timedelta

    machine.start()
    machine.wait_for_unit("vnc-desktop.service", timeout=60)
    machine.wait_for_open_port(5900, timeout=timedelta(seconds=60))
    for process in ["xfce4-session", "xfwm4", "xfce4-panel", "xfdesktop"]:
        machine.wait_until_succeeds(f"pgrep -u vnc -f '(^|/)[.]?{process}($| |-wrapped)'", timeout=timedelta(seconds=30))
    process = machine.succeed("pgrep -u vnc -x Xvnc")
    machine.succeed("python3 /etc/vnc-test.py")
    assert machine.succeed("pgrep -u vnc -x Xvnc") == process
    machine.succeed("! systemctl is-active --quiet graphical.target")
    machine.succeed("! ss -ltn | grep -q ':6100 '")
    machine.succeed("test $(stat -c %a /run/vnc-desktop/passwd) = 600")
    machine.succeed("test $(stat -c %a /var/lib/vnc) = 700")
  '';
}
