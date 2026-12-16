# ADR 0002: Short-Lived SSH Certificates

## Status
Accepted

## Context
Long-lived credentials turn any laptop theft or key disclosure into an indefinite compromise until manual revocation completes across every host.

## Decision
Issue short-lived OpenSSH certificates from `ca`:
- Operator user certificates default to `+15m` validity (`fleet-ca-sign-user`).
- Host certificates default to `+1h` validity (`fleet-ca-sign-host`).
- Rotation certificates minted internally by `fleet-ca-rotate` are valid for `+2m`.

## Consequences
- Stolen or forgotten certificates expire automatically without requiring a Key Revocation List (KRL) for routine churn.
- Emergency revocation before expiry is handled by rotating the CA (`fleet-ca-rotate`), which immediately invalidates every previously signed certificate.
- Hosts require reasonably synchronized clocks (NTP/systemd-timesyncd in production) so validity windows evaluate accurately.
