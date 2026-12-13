---
title: Reaching VPN-Confined Services
---

Nixarr exposes the UI of every VPN-confined service on [`nixarr.vpn.proxyListenAddr`](/options.html#nixarr.vpn.proxyListenAddr), which defaults to all interfaces.
Set it to `127.0.0.1` to keep the proxy local and front it with another reverse proxy such as Caddy.

The proxy backend is selected with [`nixarr.vpn.proxyImpl`](/options.html#nixarr.vpn.proxyImpl).

## nginx

The default backend is nginx.
Each service gets a virtual host that listens on `proxyListenAddr` and forwards HTTP to the service inside the VPN namespace at `192.168.15.1`.
Because nginx terminates HTTP, client addresses are preserved through `X-Forwarded-For`, and HTTP features such as websockets, headers, and TLS can be configured as usual.

## socket-proxyd

Set `nixarr.vpn.proxyImpl = "socket-proxyd"` to use a plain TCP relay backed by systemd socket activation instead.
Each service gets a `<service>-vpn.socket` and `<service>-vpn.service` pair that forwards traffic to `192.168.15.1:<port>`.

This backend is primarily useful when not requiring the real client IP at the application end for logging, filtering or rate-limiting,
or when you have configured these features through a reverse proxy like Caddy which all traffic passes through already.

## Disabling the proxy

Every service has `<service>.vpn.proxy.enable`, which defaults to `vpn.enable`.
Turning this off removes the `proxyListenAddr` listener, however the service is still published,
the namespace port mappings DNAT the host's LAN and cluster addresses to the namespace veth, and root-namespace callers use the namespace veth directly.
The listener only matters when something expects the service at `proxyListenAddr`, for example a reverse proxy on the same host.

## Public HTTPS

`<service>.expose.https.enable` is a separate exposure path,
it terminates TLS with ACME and proxies to the service on the host's loopback, it cannot be combined with `vpn.enable`.
It always uses nginx, because `socket-proxyd` cannot do TLS or ACME.

## Exporters

Prometheus exporter ports use the same backend, so a VPN-confined exporter follows the selected `proxyImpl`.
