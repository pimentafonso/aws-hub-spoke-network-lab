# 8. Hybrid DNS with Route 53 Resolver endpoints

- Status: accepted
- Date: 2026-12-06

## Context

Every path in the matrix so far connects to an address. Real systems connect
to names, and in a hybrid network the names live in two places: AWS hosts in
Route 53, on-premises hosts in an on-premises DNS server. Each side has to
resolve the other's names, and only within the segmentation the routing
already enforces.

The VPC resolver (the `.2` address) answers only from inside a VPC, and
on-premises servers are not reachable from it without help.

## Decision

**Two zones, one on each side.**

- `aws.nwlab.internal`: a Route 53 private hosted zone with `hub-svc`,
  `spoke-a` and `spoke-b`, associated with the hub and both spokes. Not with
  the consumer, which reaches spoke A only through PrivateLink (ADR 7).
- `onprem.nwlab.internal`: unbound on the on-prem router, with `host` and
  `router`. The router is already on-prem's edge and installs its packages at
  boot. The test hosts deliberately install nothing, so they boot without
  the lab's egress (`templates/test-host.sh`); the DNS server does not go
  there.

**Route 53 Resolver endpoints in the hub.**

- On-prem to AWS: unbound forwards `aws.nwlab.internal` to an inbound endpoint
  in the hub, over the VPN. Its queries leave from the router's own address;
  otherwise the kernel would pick the tunnel's 169.254 address, which nothing
  in AWS routes back.
- AWS to on-prem: a forwarding rule sends `onprem.nwlab.internal` to unbound
  through an outbound endpoint in the hub. The rule is associated with the hub
  and spoke A, the VPCs that can reach on-prem. Spoke B and the consumer do
  not get it.

Centralising both endpoints in the hub is the usual pattern: one pair serves
every VPC the rule and the zone are associated with, so adding a spoke adds an
association, not more endpoints. Each endpoint needs at least two addresses in
two zones, at $0.125 an hour each, so the pair costs $0.50 an hour, more than
the rest of the lab together.

**Fixed addresses.** The endpoints take .53 (inbound) and .54 (outbound) in
each of the hub's private subnets, so unbound's configuration can name them.
The hub's test host is pinned to 10.0.0.10, so it cannot take one of those
first; on-prem's host is pinned to 172.16.0.10, so unbound can serve its
record.

**On-prem's host asks unbound for the lab's names only.** systemd-resolved
gets unbound as a server for the routing domain `~nwlab.internal`; the VPC
resolver from DHCP stays for everything else, SSM included.

**The matrix tests names.** Seven rows connect to a DNS name rather than an
address. A target can name the host its DNS name stands for; such a row passes
only if the name resolved to that host's address. A new deny layer, `dns`,
passes only if the name did not resolve at all, and a deny for any other layer
fails if it did not resolve. So a DNS failure can never pass as a routing
deny, and a wrong answer cannot pass as an allow.

| Row | Expect | Why |
|---|---|---|
| on-prem to spoke A by name | allow | forwarded to the inbound endpoint |
| on-prem to spoke B by name | deny, routing | the name resolves; there is still no route. A name is not access |
| hub to on-prem by name | allow | the rule is associated with the hub |
| spoke A to on-prem by name | allow | the rule is associated with spoke A |
| spoke B to the hub by name | allow | the zone is associated with spoke B |
| spoke B to on-prem by name | deny, dns | the rule is not associated with spoke B |
| consumer to spoke A by name | deny, dns | the zone is not associated with the consumer |

## Consequences

- The reaper deletes Resolver endpoints, the lab's most expensive resource.
  AWS refuses to delete an outbound endpoint that a forwarding rule still
  uses, and a rule still associated with a VPC, so the reaper disassociates
  and deletes an expired endpoint's rules first, retrying on a later pass
  while a disassociation is in progress. Its policy and the boundary allow
  these deletes only on resources with the lab's tag. Moto models both
  refusals, but M5 showed that moto is not AWS: the order is tested against
  the real account before the full lab relies on it.
- That test (7 December) found what neither moto nor the documentation shows.
  The order held, but Route 53 Resolver deletes an endpoint's network
  interfaces with the caller's own credentials, and the reaper could not:
  the endpoint stopped in `ACTION_NEEDED`, still billed, while the reaper
  reported it deleted. The reaper and the boundary now allow
  `ec2:DeleteNetworkInterface` only through an AWS service
  (`aws:ViaAWSService`); the interfaces carry no tags to scope it by, and
  `aws:CalledVia` does not cover Route 53 Resolver. An endpoint in
  `ACTION_NEEDED` is retried by the next run.
- The private hosted zone is left to `lab.sh destroy`: it bills by the month,
  $0.50, and not at all if deleted within 12 hours.
- Route 53 is a global service. The GitHub plan role's region guard rail now
  exempts it, so a plan can read the hosted zone.
- Spoke B could resolve on-prem names if the rule were associated with it; it
  still could not connect. Leaving it out keeps DNS in step with routing, and
  the `onprem-to-spoke-b-by-name` row shows the opposite case: a name that
  resolves to an address nothing routes to.
