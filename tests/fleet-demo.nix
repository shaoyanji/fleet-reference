{
  self,
  pkgs,
  lib,
  sops-nix,
}:
let
  fleetModules = [
    ../modules/ssh-ca.nix
    ../modules/sops.nix
    ../modules/drift.nix
    ../modules/backup.nix
    ../modules/ci.nix
  ];

  commonNodeConfig = {
    imports = [ ../hosts/common.nix ] ++ fleetModules;
    boot.loader.grub.enable = lib.mkForce false;
    system.switch.enable = lib.mkForce true;
    virtualisation = {
      memorySize = 1024;
      cores = 2;
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "fleet-reference-demo";
  node.specialArgs = {
    inherit sops-nix;
  };

  nodes = {
    ca =
      { ... }:
      {
        imports = [
          commonNodeConfig
          ../hosts/ca.nix
        ];
      };

    app =
      { lib, ... }:
      {
        imports = [
          commonNodeConfig
          ../hosts/app.nix
        ];

        specialisation.broken.configuration = {
          systemd.services.fleet-app.serviceConfig = {
            ExecStart = lib.mkForce "/nonexistent/broken-fleet-app";
            Restart = lib.mkForce "no";
          };
        };
      };

    web =
      { ... }:
      {
        imports = [
          commonNodeConfig
          ../hosts/web.nix
        ];
      };

    restore =
      { ... }:
      {
        imports = [ commonNodeConfig ];
        networking.hostName = "restore";
        fleet = {
          sshCa.role = "member";
          sops.enable = false;
          drift.enable = false;
        };
      };
  };

  testScript = ''
    def banner(msg):
        print(f"\n{'=' * 72}\n{msg}\n{'=' * 72}", flush=True)

    def pass_line(idx, label):
        print(f"[{idx}/7] {label} ... PASS", flush=True)

    serial_stdout_off()
    start_all()
    for node in (ca, app, web, restore):
        node.wait_for_unit("multi-user.target")
        node.wait_for_unit("sshd.service")

    banner("FLEET-REFERENCE DEMO: 7 END-TO-END CHECKS ON LIVE NIXOS VMS")

    # ------------------------------------------------------------------
    # CHECK 1: SSH CA issues short-lived host & user certs;
    #          app accepts CA-signed operator key and rejects unsigned key.
    # ------------------------------------------------------------------
    banner("CHECK 1: SSH CA host & user certificates (accept signed, reject unsigned)")
    ca.succeed("fleet-ca-init")

    user_ca_pub = ca.succeed("cat /var/lib/fleet-ca/user_ca.pub").strip()
    host_ca_pub = ca.succeed("cat /var/lib/fleet-ca/host_ca.pub").strip()

    # Distribute CA public keys and sign short-lived host certificates for every VM
    for name, node in (("ca", ca), ("app", app), ("web", web), ("restore", restore)):
        node.succeed(f"printf '%s\\n' '{user_ca_pub}' > /tmp/ca_user_key.pub && fleet-ca-install-user-ca /tmp/ca_user_key.pub")
        node.succeed(f"printf '%s\\n' '{host_ca_pub}' > /tmp/ca_host_key.pub && fleet-ca-install-host-ca /tmp/ca_host_key.pub")
        host_pub = node.succeed("cat /etc/ssh/ssh_host_ed25519_key.pub").strip()
        ca.succeed(f"printf '%s\\n' '{host_pub}' > /tmp/{name}_host.pub")
        ca.succeed(f"fleet-ca-sign-host /tmp/{name}_host.pub {name} +1h")
        host_cert = ca.succeed(f"cat /tmp/{name}_host-cert.pub").strip()
        node.succeed(f"printf '%s\\n' '{host_cert}' > /tmp/host-cert.pub && fleet-ca-install-host-cert /tmp/host-cert.pub")

    cert_info = app.succeed("ssh-keygen -L -f /etc/ssh/ssh_host_ed25519_key-cert.pub")
    print(cert_info, flush=True)
    assert "host certificate" in cert_info

    # Create two operator keypairs on ca: one CA-signed, one unsigned
    ca.succeed("rm -f /tmp/op_signed* /tmp/op_unsigned*")
    ca.succeed('ssh-keygen -q -t ed25519 -N "" -C "operator-signed" -f /tmp/op_signed')
    ca.succeed('ssh-keygen -q -t ed25519 -N "" -C "operator-unsigned" -f /tmp/op_unsigned')
    ca.succeed("fleet-ca-sign-user /tmp/op_signed.pub operator-demo operator +15m")

    # Signed key MUST succeed (verifying host cert via @cert-authority in /etc/ssh/ssh_known_hosts)
    whoami = ca.succeed(
        "ssh -n -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes "
        "-o UserKnownHostsFile=/etc/ssh/fleet_known_hosts "
        "-i /tmp/op_signed operator@app 'whoami && hostname'"
    ).strip()
    print(f"Signed operator SSH to app succeeded:\n{whoami}", flush=True)
    assert "operator" in whoami and "app" in whoami

    # Unsigned key MUST be rejected
    rc, out = ca.execute(
        "ssh -n -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes "
        "-o UserKnownHostsFile=/etc/ssh/fleet_known_hosts "
        "-i /tmp/op_unsigned operator@app 'whoami' 2>&1"
    )
    print(f"Unsigned operator SSH to app exited {rc}: {out.strip()}", flush=True)
    assert rc != 0, "Expected unsigned SSH key to be rejected by app"
    pass_line(1, "SSH CA host & user certs (accept signed, reject unsigned)")

    # ------------------------------------------------------------------
    # CHECK 2: Single-command CA rotation invalidates the old operator cert.
    # ------------------------------------------------------------------
    banner("CHECK 2: Single-command CA rotation invalidates old operator cert")
    rotate_out = ca.succeed("fleet-ca-rotate app web restore")
    print(rotate_out.strip(), flush=True)

    # Old operator cert MUST now be rejected by app
    rc_old, out_old = ca.execute(
        "ssh -n -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes "
        "-o UserKnownHostsFile=/etc/ssh/fleet_known_hosts "
        "-i /tmp/op_signed operator@app 'whoami' 2>&1"
    )
    print(f"Old operator cert after rotation exited {rc_old}: {out_old.strip()}", flush=True)
    assert rc_old != 0, "Expected old operator cert to be rejected after CA rotation"

    # Re-signing with the NEW CA restores access
    ca.succeed("fleet-ca-sign-user /tmp/op_signed.pub operator-demo-rotated operator +15m")
    whoami_new = ca.succeed(
        "ssh -n -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes "
        "-o UserKnownHostsFile=/etc/ssh/fleet_known_hosts "
        "-i /tmp/op_signed operator@app 'whoami'"
    ).strip()
    print(f"Re-signed operator cert after rotation succeeded: {whoami_new}", flush=True)
    assert whoami_new == "operator"
    pass_line(2, "CA key rotation invalidates old operator cert in one command")

    # ------------------------------------------------------------------
    # CHECK 3: Per-host sops-nix secret decrypted at boot on app (0600),
    #          absent and undecryptable on web.
    # ------------------------------------------------------------------
    banner("CHECK 3: Per-host sops-nix secret (app 0600 at boot, web absent/unreadable)")
    prov_out = app.succeed("fleet-sops-provision 'ephemeral-fleet-db-secret'")
    print(prov_out.strip(), flush=True)

    # Copy the ciphertext (NOT the age key) to web to prove web cannot decrypt it
    ciphertext = app.succeed("cat /var/lib/sops-nix/secrets.yaml")
    web.succeed(f"cat <<'EOF' > /tmp/app-secrets.yaml\n{ciphertext}\nEOF")

    # Reboot app so sops-nix decrypts the secret at boot
    app.shutdown()
    app.start()
    app.wait_for_unit("multi-user.target")
    app.wait_for_unit("sshd.service")
    app.wait_for_unit("fleet-app.service")

    app_stat = app.succeed("stat -c '%a %n' /run/secrets/app_db_password").strip()
    app_val = app.succeed("cat /run/secrets/app_db_password").strip()
    print(f"app secret: {app_stat} (decrypted length={len(app_val)})", flush=True)
    assert app_stat.startswith("600 "), f"Expected 0600 permissions, got: {app_stat}"
    assert app_val == "ephemeral-fleet-db-secret"

    rc_web_file, web_file_out = web.execute("ls -la /run/secrets/app_db_password 2>&1")
    print(f"web secret check (exit {rc_web_file}): {web_file_out.strip()}", flush=True)
    assert rc_web_file != 0, "Expected /run/secrets/app_db_password not to exist on web"

    rc_web_dec, web_dec_out = web.execute("sops --decrypt /tmp/app-secrets.yaml 2>&1")
    print(f"web sops decrypt attempt (exit {rc_web_dec}): {web_dec_out.strip().splitlines()[0]}", flush=True)
    assert rc_web_dec != 0, "Expected web to be unable to decrypt app's sops secret"
    pass_line(3, "Per-host sops-nix secret (app 0600 at boot, web absent/unreadable)")

    # ------------------------------------------------------------------
    # CHECK 4: Drift detection on web systemd-networkd & switch restore.
    # ------------------------------------------------------------------
    banner("CHECK 4: Drift detection on web systemd-networkd & restore via switch")
    web.succeed("fleet-drift-check")

    # Hand-modify systemd-networkd config on web (overwrite managed unit + add rogue file)
    web.succeed(
        "rm -f /etc/systemd/network/20-fleet0.network && "
        "printf '[Match]\\nName=fleet0\\n[Network]\\nAddress=10.99.0.99/24\\n' > /etc/systemd/network/20-fleet0.network && "
        "printf '[Match]\\nName=rogue0\\n' > /etc/systemd/network/99-rogue.network"
    )

    rc_drift, drift_out = web.execute("fleet-drift-check 2>&1")
    print(drift_out.strip(), flush=True)
    assert rc_drift != 0, "Expected fleet-drift-check to exit non-zero after manual edit"
    assert "DRIFT DETECTED" in drift_out

    # Re-apply declared NixOS configuration (nixos-rebuild switch equivalent)
    web.succeed("/run/current-system/bin/switch-to-configuration switch")
    clean_out = web.succeed("fleet-drift-check")
    print(clean_out.strip(), flush=True)
    assert "NO DRIFT" in clean_out
    pass_line(4, "Drift detected on web systemd-networkd and restored by switch")

    # ------------------------------------------------------------------
    # CHECK 5: CI gate — dry-activate of each host (ca, app, web).
    # ------------------------------------------------------------------
    banner("CHECK 5: CI gate — dry-activate on ca, app, web")
    for name, node in (("ca", ca), ("app", app), ("web", web)):
        out = node.succeed("fleet-dry-activate-check 2>&1")
        print(f"dry-activate on {name}: OK\n{out.strip()}", flush=True)
    pass_line(5, "CI gate dry-activate succeeded on ca, app, web")

    # ------------------------------------------------------------------
    # CHECK 6: Rollback — broken generation N+1 rolled back to healthy N.
    # ------------------------------------------------------------------
    banner("CHECK 6: Generation rollback from broken N+1 to healthy N")
    healthy_sys = app.succeed("readlink -f /run/current-system").strip()
    broken_sys = app.succeed("readlink -f /run/current-system/specialisation/broken").strip()

    # Register Generation 1 (healthy) and Generation 2 (broken ExecStart)
    app.succeed(f"nix-env -p /nix/var/nix/profiles/system --set {healthy_sys}")
    app.succeed(f"nix-env -p /nix/var/nix/profiles/system --set {broken_sys}")

    # Activate broken Generation 2
    rc_bad, bad_out = app.execute("/nix/var/nix/profiles/system/bin/switch-to-configuration switch 2>&1")
    print(f"Activating broken generation 2 exited {rc_bad}", flush=True)
    rc_svc_bad, svc_bad = app.execute("systemctl is-active fleet-app.service 2>&1")
    print(f"fleet-app.service on broken generation 2: {svc_bad.strip()} (exit {rc_svc_bad})", flush=True)
    assert rc_svc_bad != 0, "Expected fleet-app.service to fail on broken generation 2"

    gens_before = app.succeed("nixos-rebuild list-generations")
    print(f"Generations before rollback:\n{gens_before.strip()}", flush=True)

    # Roll back to Generation 1
    app.succeed("nixos-rebuild switch --rollback --no-reexec")
    app.wait_for_unit("fleet-app.service")
    svc_ok = app.succeed("systemctl is-active fleet-app.service").strip()
    gens_after = app.succeed("nixos-rebuild list-generations")
    print(f"fleet-app.service after rollback: {svc_ok}", flush=True)
    print(f"Generations after rollback:\n{gens_after.strip()}", flush=True)
    assert svc_ok == "active"
    assert "1 " in gens_after or "1\t" in gens_after
    pass_line(6, "Rollback from broken generation 2 to healthy generation 1")

    # ------------------------------------------------------------------
    # CHECK 7: Backup export over SSH & restore into fresh VM.
    # ------------------------------------------------------------------
    banner("CHECK 7: Backup export over SSH & restore into fresh VM")
    app.succeed("mkdir -p /var/lib/fleet-app/data && printf 'fleet-ledger-42\\n' > /var/lib/fleet-app/data/ledger.txt")

    # Mint a short-lived cert for backup transfer over SSH
    ca.succeed('ssh-keygen -q -t ed25519 -N "" -C "backup-agent" -f /tmp/backup_key')
    ca.succeed("fleet-ca-sign-user /tmp/backup_key.pub backup-agent operator +15m")
    bk_priv = ca.succeed("cat /tmp/backup_key")
    bk_cert = ca.succeed("cat /tmp/backup_key-cert.pub")

    for node in (app, restore):
        node.succeed(f"cat <<'EOF' > /tmp/backup_key\n{bk_priv}\nEOF\nchmod 0600 /tmp/backup_key")
        node.succeed(f"cat <<'EOF' > /tmp/backup_key-cert.pub\n{bk_cert}\nEOF\nchmod 0644 /tmp/backup_key-cert.pub")

    export_out = app.succeed("fleet-backup-export root@ca /var/tmp/app-snapshot.tar.gz /tmp/backup_key")
    print(export_out.strip(), flush=True)

    tar_list = ca.succeed("tar -tzf /var/tmp/app-snapshot.tar.gz")
    print(f"Backup archive contents:\n{tar_list.strip()}", flush=True)
    assert "data/ledger.txt" in tar_list
    assert "ssh/ssh_host_ed25519_key" in tar_list
    assert "age/recipient.txt" in tar_list
    assert "user_ca" not in tar_list and "key.txt" not in tar_list

    restore_out = restore.succeed("fleet-backup-restore root@ca /var/tmp/app-snapshot.tar.gz /tmp/backup_key")
    print(restore_out.strip(), flush=True)

    restored_data = restore.succeed("cat /var/lib/fleet-app/data/ledger.txt").strip()
    orig_host_pub = app.succeed("cat /etc/ssh/ssh_host_ed25519_key.pub").strip()
    restored_host_pub = restore.succeed("cat /etc/ssh/ssh_host_ed25519_key.pub").strip()
    orig_recipient = app.succeed("cat /var/lib/sops-nix/age-recipient.txt").strip()
    restored_recipient = restore.succeed("cat /var/lib/sops-nix/age-recipient.txt").strip()

    assert restored_data == "fleet-ledger-42"
    assert restored_host_pub == orig_host_pub
    assert restored_recipient == orig_recipient
    print(f"Verified restored data='{restored_data}', SSH host key & age recipient match.", flush=True)
    pass_line(7, "Backup exported over SSH and restored into fresh VM")

    banner("ALL 7/7 FLEET-REFERENCE CHECKS PASSED")
  '';
}
