# aws-hub-spoke-network-lab

A hub-and-spoke AWS networking lab in Terraform: Transit Gateway segmentation,
centralised egress, site-to-site VPN with BGP, PrivateLink across overlapping
CIDRs, and an automated connectivity test. Each session deploys it, measures
it and destroys it.

> **Status:** M0 to M6 are done. M5 ran the whole lab end to end and left it
> for the TTL reaper, which missed two resources; after the fix, a full lab
> left to the reaper on 6 December was cleared in one scheduled run, 15.8 min
> after expiry. M6 added hybrid DNS on 7 December: 26 of 26 matrix rows,
> after a test against the real account found that the reaper could not
> fully delete a Resolver endpoint. November's bill is final: $1.03 before
> credits. Every number here is measured, with how and when. The
> [write-up](docs/write-up.md) tells the story.

## What it will show

- **Segmentation with Transit Gateway route tables.** Two spokes reach shared
  services in the hub but not each other. The simulated on-premises network
  reaches the hub and one spoke only.
- **Centralised egress.** Spokes reach the IPv4 internet through one NAT in
  the hub, either a NAT Gateway or a NAT instance, compared on cost. IPv6
  leaves each VPC through its own egress-only internet gateway, because IPv6
  egress cannot be centralised without self-managed NAT66
  ([ADR 5](docs/adr/0005-centralised-ipv4-egress-per-vpc-ipv6-egress.md)).
- **Site-to-site VPN with BGP.** Both tunnels terminate on strongSwan and FRR,
  running on a t4g.micro in a VPC that plays the on-premises network. One tunnel
  is cut and the BGP failover time is measured.
- **PrivateLink where routing cannot work.** A consumer VPC whose CIDR overlaps
  a spoke reaches that spoke's service through an interface endpoint and an NLB.
- **Hybrid DNS.** A private hosted zone for the AWS hosts, a DNS server on
  the on-prem router, and Route 53 Resolver endpoints in the hub between them,
  resolving each side's names only where routing already allows the
  connection ([ADR 8](docs/adr/0008-hybrid-dns-with-resolver-endpoints.md)).
- **Evidence.** VPC Flow Logs in S3 queried with Athena, Reachability Analyzer
  for selected paths, and the real cost per session from the AWS bill.

## Architecture

![Target architecture: a hub VPC with NAT and egress-only internet gateway attached to a Transit Gateway with four route tables; spokes A and B reach the hub but not each other; a simulated on-premises VPC connects over a two-tunnel VPN with BGP and reaches spoke A only; a consumer VPC with spoke A's CIDR reaches spoke A's NLB through PrivateLink; the always-on account root holds the plan role, state, TTL reaper and budget](docs/architecture.svg)

Every box is built and has been tested in a real session. Red dashed lines
are connections the matrix expects to fail. Between sessions only the
always-on account root exists; the lab is deployed for one session at a time.

| Area | Services |
|---|---|
| Network | VPC (dual-stack), Transit Gateway, NAT Gateway, NAT instance, egress-only internet gateway |
| Hybrid | AWS Site-to-Site VPN, BGP, strongSwan and FRR on EC2 |
| Private access | PrivateLink endpoint service, Network Load Balancer |
| DNS | Route 53 private hosted zone, Route 53 Resolver inbound and outbound endpoints, unbound on EC2 |
| Evidence | VPC Flow Logs, S3, Athena, Reachability Analyzer, SSM Run Command |
| Safety | TTL reaper (Lambda, EventBridge Scheduler), AWS Budgets |
| Delivery | Terraform, GitHub Actions with OIDC (plan only) |

## Milestones

Each milestone is one session. Costs are estimates from the AWS Price List
(eu-west-1, November 2026); the status gives the billed figure where the
bill was checked.

| | Milestone | Deployed | Estimate | Status |
|---|---|---|---|---|
| M0 | Repository bootstrap: layout, connectivity matrix format, lint and tests in CI, ADRs | 0 h | $0 | done |
| M1 | Account root: state, GitHub plan role, boundary, TTL reaper, budget | ~0.5 h | ~$0.01 | done |
| M2 | VPCs, Transit Gateway segmentation, centralised egress, matrix runner | 0.3 h | ~$0.65 | done; billed with M3, see below |
| M3 | Site-to-site VPN with BGP, tunnel failover measurement | 0.5 h | ~$0.18 | done; $0.28 billed for M2 and M3 together |
| M4 | PrivateLink across overlapping CIDRs, flow logs with Athena, Reachability Analyzer | 0.5 h | ~$0.50 | done; $0.20 billed |
| M5 | End-to-end session, safety net test, cost from the bill, write-up | 1.1 h, 2 resources 1.8 h | ~$0.70 | done; $0.55 billed; reaper missed 2, fixed |
| M6 | Hybrid DNS with Route 53 Resolver endpoints | 0.6 h, test endpoints 0.4 h | ~$0.70 | done; $0.55 billed, $0.30 of it untagged Resolver; reaper fixed for Resolver endpoints |

## The connectivity matrix

[`tests/matrix.yaml`](tests/matrix.yaml) lists every connection the design
cares about, with the expected result: 19 rows, 11 allows and 8 denies. Each
deny names the layer that should stop it, a security group or routing (see
[ADR 3](docs/adr/0003-connectivity-matrix-as-test-contract.md)). For example:

```yaml
- id: spoke-a-to-spoke-b
  from: spoke-a
  to: spoke-b
  port: 80
  family: ipv4
  expect: deny
  layer: routing
  stage: m2
  reason: rt-spoke-a blackholes 10.0.0.0/8; only the hub's more specific /16 is propagated.
```

CI validates the file. From M2, every deploy runs it against the live lab and
fails on any difference.

**Measured, 20 November 2026 (M2).** The 11 M2 rows passed on the first run
with each NAT option, from the reports in [`docs/results/`](docs/results/):

| Egress | Report | Result |
|---|---|---|
| NAT Gateway | [m2-nat-gateway-2026-11-20T0928Z](docs/results/m2-nat-gateway-2026-11-20T0928Z.md) | 11 of 11 |
| NAT instance (t4g.micro) | [m2-nat-instance-2026-11-20T0938Z](docs/results/m2-nat-instance-2026-11-20T0938Z.md) | 11 of 11 |

Spoke to spoke timed out on IPv4 and IPv6, the hub's admin port timed out from
a spoke, and every allowed connection completed in 1 to 2 ms. From the same
session:

- `terraform apply` of the 153 resources took 3 min 36 s, and `destroy` 4 min
  28 s, after which nothing billable was left: no VPC, Transit Gateway,
  attachment, NAT, Elastic IP, instance, volume or network interface.
- Switching a running lab from the NAT Gateway to the NAT instance failed once:
  releasing the Elastic IP raced the deletion of the NAT Gateway's network
  interface (`InvalidNetworkInterfaceID.NotFound`). A second apply finished it.
- The test hosts reach SSM through the centralised egress, as there are no VPC
  endpoints. Deleting the NAT Gateway broke their open SSM connections, and the
  first matrix run after the switch timed out after 5 minutes waiting for the
  hub host, which still showed as online. Its result arrived later, and a run
  a few minutes after that passed. Changing the egress cuts the lab's
  management plane too.
- Billed cost: see below. M2 and M3 ran on the same day, and Cost Explorer's
  finest free granularity is a day, so they are billed together.

**Measured, 20 November 2026 (M3).** With the VPN up, the 16 M3 rows passed
on the first run:
[m3-nat-gateway-2026-11-20T1452Z](docs/results/m3-nat-gateway-2026-11-20T1452Z.md).
On-prem reached the hub in 6 ms and spoke A in 3 ms, and spoke A reached
on-prem in 10 ms, all through the tunnel. Spoke B to on-prem and on-prem to
spoke B both timed out: spoke B's route table blackholes 172.16.0.0/12 and
`rt-vpn` has no route to spoke B
([ADR 6](docs/adr/0006-site-to-site-vpn-with-bgp.md)). The 11 M2 rows still
passed. Destroying the 261 resources and checking for leftovers took 5 min
30 s, and a direct check found no VPC, Transit Gateway, attachment, VPN
connection, customer gateway, NAT, Elastic IP, instance, volume, network
interface or VPN key parameter left.

**Billed, 20 November 2026 (M2 and M3).** Cost Explorer, queried on 23
November for the `Project` tag, shows **$0.279** for the day before credits
and $0.00 after them; AWS still marks it estimated.

| Usage | Quantity | Cost |
|---|---|---|
| NAT Gateway hours | 3 h | $0.144 |
| Transit Gateway attachment hours | 1 h | $0.050 |
| VPN connection hours (M3 only) | 1 h | $0.050 |
| t4g.micro instance hours | 2.76 h | $0.025 |
| Public IPv4 addresses | 1.23 h | $0.006 |
| EBS, S3 requests and the rest | | $0.003 |

Two things do not add up yet. Three Transit Gateway attachments ran in each
session, so I expected about 6 attachment-hours, not 1; the untagged view
shows the same 1 hour, so it is not a tagging gap. And about 0.6 h of public
IPv4 address time was billed without the lab's tag (about $0.003). Both are
checked again when the month's bill is final.

**Billed, November 2026 (final).** Cost Explorer, queried on 6 December, no
longer marks any of it estimated. The lab's tag carried **$1.033** for the
month before credits, $0.00 after them, and the four session days account
for all of it:

| Day | Session | Billed (before credits) |
|---|---|---|
| 18 Nov | M1, one Elastic IP | $0.002 |
| 20 Nov | M2 and M3 | $0.279 |
| 23 Nov | M4 | $0.203 |
| 24 Nov | M5 | $0.549 |

Neither discrepancy went away in the final bill:

- Transit Gateway attachment-hours: 1, 2 and 4 on the three lab days, about
  half or less of what the attachments that ran would suggest. The untagged
  view adds none.
- Public IPv4 time without the lab's tag: 0.58 h, 0.30 h and 1.04 h. While
  the lab was up on 6 December, its only public IPv4 addresses were two
  tagged Elastic IPs (the NAT Gateway's and the VPN router's), so the
  untagged time is not an address the lab allocates.

**Billed, 6 December 2026 (the full-lab reaper test).** Cost Explorer,
queried on 8 December and still marked estimated, shows **$0.671** for the
lab's tag before credits and $0.00 after them, against an estimate of about
$0.60: the first session over its estimate, by about 12%. The lab ran from
the first apply at 00:49 UTC until the reaper's run ended at 02:03.

| Usage | Quantity | Cost |
|---|---|---|
| Transit Gateway attachment hours | 4 h | $0.200 |
| NAT Gateway hours | 3 h | $0.144 |
| VPN connection hours | 2 h | $0.100 |
| VPC endpoint hours | 8 h | $0.088 |
| t4g.micro instance hours | 6.91 h | $0.064 |
| Load balancer hours | 2 h | $0.050 |
| Public IPv4 addresses | 3.35 h | $0.017 |
| EBS, S3 requests | | $0.008 |

Against the two discrepancies:

- Transit Gateway: 4 attachment-hours for 4 attachments (3 VPC, 1 VPN) that
  ran about 1.2 h each, so about 4.8 expected. Closer than November, still
  a little under.
- Public IPv4 without the lab's tag: 1.17 h ($0.006) again. That is about
  one address for the VPN connection's 1.2 h, not two, so the VPN
  connection's two outside addresses explain it only if AWS bills one of
  them, or each for part of the time. Still not confirmed.
- Also untagged that day: $0.20 for 20 Cost Explorer API requests, at $0.01
  each. They were the bill checks, not the lab, so they are left out of the
  lab's figure; the checks now use as few queries as possible.

**Billed, 7 December 2026 (M6).** Cost Explorer, queried on 8 December at
17:33 UTC and still marked estimated, shows **$0.554** for the session
before credits, $0.00 after them, against an estimate of about $0.70. More
than half of it is not under the lab's tag:

| Usage | Tag | Quantity | Cost |
|---|---|---|---|
| Resolver endpoint network interfaces | none | 2.36 h | $0.295 |
| NAT Gateway hours | lab | 2 h | $0.096 |
| VPN connection hours | lab | 1 h | $0.050 |
| VPC endpoint hours | lab | 4 h | $0.044 |
| t4g.micro instance hours | lab | 3.04 h | $0.028 |
| Load balancer hours | lab | 1 h | $0.025 |
| Public IPv4 addresses | lab | 1.56 h | $0.008 |
| Public IPv4 addresses | none | 0.51 h | $0.003 |
| EBS, S3 requests, Athena | lab | | $0.005 |

- The Resolver endpoints carry the lab's tag, but AWS bills their network
  interfaces without it, so a cost view filtered on the tag misses the most
  expensive part of M6. The lab's two endpoints ran 2 interfaces each for
  about 0.6 h and the reaper test endpoints about 0.4 h, about 3
  interface-hours; 2.36 were billed.
- No Transit Gateway attachment-hours were billed for the day, tagged or
  not, though the lab ran 4 attachments for about 0.6 h, about $0.12.
  Transit Gateway data processing was billed for the same day, and nothing
  appeared on 8 December, so the hours look missing rather than late. It is
  the same gap as November's, larger; I have not found why.

**Measured, 23 November 2026 (M4).** All 19 rows passed on the first run:
[m4-nat-gateway-2026-11-23T2134Z](docs/results/m4-nat-gateway-2026-11-23T2134Z.md).
The three new rows are the consumer VPC, which uses spoke A's range:

- Through the PrivateLink endpoint (10.1.1.132, an address in the consumer's
  own range) it reached spoke A's web port in 2 ms.
- Its probe straight to spoke A's host, 10.1.0.10, failed at once with "No
  route to host": inside the consumer that address is local, and nothing in
  the consumer VPC has it.
- Its probe to the internet timed out; it has no route out.

**Measured, 24 November 2026 (M5).** The first two runs failed the three VPN
rows and passed the other 16:
[0025Z](docs/results/m4-nat-gateway-2026-11-24T0025Z.md),
[0026Z](docs/results/m4-nat-gateway-2026-11-24T0026Z.md). Both BGP sessions
were Established, but AWS had sent no prefixes on either, and AWS's own
telemetry showed both tunnels UP. The sessions had come up while Terraform was
still creating the VPN attachment's route table association and propagations.
A soft refresh (`clear ip bgp * soft in`) changed nothing; a hard reset at
00:28:02 brought 10.0.0.0/16 and 10.1.0.0/16 on both sessions within 12 s,
and the next run passed 19 of 19:
[0028Z](docs/results/m4-nat-gateway-2026-11-24T0028Z.md). The failover
script's readiness check now waits for routes, not only Established, and
resets the sessions once if AWS sends none for 120 s. (The session ran with
the M4 stage, so its reports carry the `m4-` prefix.)

**Measured, 6 December 2026.** 19 of 19 on the first run, with BGP ready
before the matrix started, so M5's readiness fix held:
[m4-nat-gateway-2026-12-06T0104Z](docs/results/m4-nat-gateway-2026-12-06T0104Z.md).

**Measured, 7 December 2026 (M6).** 26 of 26, the seven DNS rows included,
on the third apply:
[m6-nat-gateway-2026-12-07T1544Z](docs/results/m6-nat-gateway-2026-12-07T1544Z.md).

- The first apply failed on six security group rules: EC2 accepts no
  apostrophe in a rule's description ("on-prem's"), and neither validate nor
  plan checks it. A unit test now checks every security group description
  against the characters EC2 accepts.
- The second ran the matrix, and 22 of 26 passed
  ([1540Z](docs/results/m6-nat-gateway-2026-12-07T1540Z.md)). All four rows
  that cross between on-prem and AWS failed with names that did not
  resolve, while the two `dns` denies and spoke B's lookup in the private
  zone passed. unbound had never started: Ubuntu's default configuration
  points it at a DNSSEC root key from a recommended package, which the
  router's `--no-install-recommends` leaves out, so `unbound-checkconf`
  failed and the router's script stopped there. The script now removes that
  default; the lab's zones are unsigned. The third apply replaced the router
  with the fixed script.
- The deny rows did their job: a broken resolver could not pass as a
  routing deny, because a `routing` deny now fails if its name did not
  resolve (`onprem-to-spoke-b-by-name` failed with the rest).
- The matrix's wait checked tunnels and BGP only, which were fine. It now
  also waits for the router's ready marker, and fails at once with the
  router log's last lines if the router's setup has stopped.

## Evidence: flow logs and Reachability Analyzer

A timeout looks the same whatever stopped it, so M4 checks that the layer each
deny names is the one that acted
([ADR 7](docs/adr/0007-privatelink-and-flow-log-evidence.md)).

**Flow logs, 23 November 2026.** `bash scripts/lab.sh evidence` ran the matrix,
then polled Athena every 60 s until every row had its evidence:
[m4-flowlogs-2026-11-23T2141Z](docs/results/m4-flowlogs-2026-11-23T2141Z.md).

| Row | Rows | Flow logs showed |
|---|---|---|
| allow | 8 | 1 ACCEPT at the destination's interface each, and no REJECT |
| deny, security group | 1 | spoke A to the hub's admin port: 1 REJECT at the hub host, no ACCEPT |
| deny, routing | 6 | no record in the destination VPC, whose logs had arrived past the window |
| to the internet | 4 | not checked: the destination is outside the lab |

15 of 15 rows were confirmed. The PrivateLink row was checked at the
endpoint's interface in the consumer VPC. The last row's evidence was in
Athena 6.7 minutes after the probes ended (to within the 60 s poll), so
delivery, not the query, sets the pace.

**Reachability Analyzer, 23 November 2026.** Three analyses, $0.10 each:
[m4-reachability-2026-11-23T2142Z](docs/results/m4-reachability-2026-11-23T2142Z.md).

| Path | Matrix says | Analyzer said |
|---|---|---|
| hub to spoke A's admin port | allow | path found |
| spoke A to the hub's admin port | deny, security group | `ENI_SG_RULES_MISMATCH`, one security group |
| spoke A to spoke B | deny, routing | `TGW_RTB_NO_ROUTE_TO_TGW_ATTACHMENT`, `rt-spoke-a` |

For spoke A to spoke B the analyzer reports no route to an attachment,
although `rt-spoke-a` does match 10.2.0.0/16: its 10.0.0.0/8 route is a
blackhole. I listed the table's routes during the session to confirm it; the
analyzer reports a blackhole match with the same code as a missing route.

**Session, 23 November 2026.**

- `terraform apply` created 305 of the 306 resources in 6 min 26 s and failed
  on the last: EC2 rejects an apostrophe in a security group rule's
  description. The re-plan also showed that any second apply, such as
  `lab.sh extend`, would have turned source/destination checking back on for
  the on-prem router, stopping it forwarding, and removed its IPv6 address,
  which its subnet assigns anyway. That bug dates from M3. Both are fixed; the
  re-plan then added only the missing rule.
- The first `destroy` stopped after 6 minutes on the three Reachability
  Analyzer paths: AWS will not delete a path that still has analyses. The
  NAT, VPN, Transit Gateway, NLB, endpoints and flow log bucket were already
  gone; the five test hosts were left. I deleted the analyses and a second
  destroy removed the last 99 resources in 1 min 5 s. `evidence.py` now
  deletes its analyses once the report is written.
- A direct check then found no VPC, Transit Gateway, attachment, VPN
  connection, customer gateway, NAT, Elastic IP, instance, volume, network
  interface, VPC endpoint, endpoint service, load balancer, flow log,
  Reachability Analyzer path or analysis, flow log bucket, Glue database,
  Athena workgroup or VPN key parameter.
- The lab was up from 21:22 to 21:50 UTC. The estimate is about $0.50,
  $0.30 of it the analyses; $0.203 was billed (see the connectivity matrix
  section).

**Flow logs, 24 November 2026 (M5).** 15 of 15 rows confirmed again, with
every row's evidence in Athena 4.5 minutes after the probes ended:
[m4-flowlogs-2026-11-24T0033Z](docs/results/m4-flowlogs-2026-11-24T0033Z.md).
Reachability Analyzer was not repeated.

**Flow logs, 7 December 2026 (M6).** 20 of 20 checkable rows confirmed,
evidence in Athena 4.5 minutes after the probes ended:
[m6-flowlogs-2026-12-07T1550Z](docs/results/m6-flowlogs-2026-12-07T1550Z.md).
The five name rows that connect show ACCEPT at the destination like their
address twins; `onprem-to-spoke-b-by-name` shows no record in spoke B, so
the name resolved and routing stopped the packet. The two `dns` denies have
nothing to check: no packet left.

## VPN failover

`bash scripts/lab.sh failover` cuts tunnel 1 on the on-prem router by dropping
all traffic to and from its AWS endpoint, so neither side says goodbye, as with
a failed link. Meanwhile the on-prem host opens a TCP connection to spoke A
every 0.2 s with a 0.5 s timeout. After 90 s the cut is lifted and strongSwan
re-initiates the tunnel. BGP uses AWS's timers: keepalive 10 s, hold 30 s.

**Measured, 20 November 2026,** three runs
([m3-failover-2026-11-20T1504Z](docs/results/m3-failover-2026-11-20T1504Z.md)):

| Run | BGP down after | Outage | Probes lost | Path while cut | BGP up after restore |
|---|---|---|---|---|---|
| 1 | 21.5 s | 39.8 s | 79 | tunnel 2 | 2.2 s |
| 2 | 23.5 s | 41.3 s | 82 | tunnel 2 | 50.0 s |
| 3 | 26.5 s | 43.3 s | 86 | tunnel 2 | 1.1 s |

- **Median outage 41.3 s** (39.8 to 43.3 s). The on-prem router dropped the
  tunnel 1 session 21.5 to 26.5 s after the cut, which is the 30 s hold timer
  less the time since the last keepalive. AWS does not support BFD on VPN
  tunnels, so the hold timer is the floor.
- The outage lasted 17 to 18 s longer than that. A TCP handshake needs both
  directions, and the return path only moves when the Transit Gateway drops
  tunnel 1's routes. My reading is that this is AWS's own hold timer plus
  route propagation; the test does not time the AWS side directly.
- While cut, tunnel 1's interface received nothing and tunnel 2's about 800
  packets in each run, so every flow moved, as active/standby intends.
- Failback lost no probes: tunnel 2 kept working until tunnel 1 took over.
  BGP came back 1.1 and 2.2 s after the restore in runs 1 and 3. In run 2 it
  took 50 s, and tunnel 1 then received only 11 packets in the remaining
  40 s, so AWS kept return traffic on tunnel 2. The test records only BGP
  neighbour changes, so the cause is not known; M5 repeats the test with the
  strongSwan log captured.
- AWS's tunnel status (`VgwTelemetry`, polled every 5 s) showed tunnel 1 down
  63 to 89 s after the cut and, in runs 1 and 3, up again about 74 and 83 s
  after the restore. It lags the data path by a minute or more, so it is no
  use for timing a failover.

**Measured, 24 November 2026 (M5),** three runs
([m4-failover-2026-11-24T0045Z](docs/results/m4-failover-2026-11-24T0045Z.md)):

| Run | BGP down after | Outage | Probes lost | Path while cut | BGP up after restore |
|---|---|---|---|---|---|
| 1 | 29.3 s | 45.8 s | 91 | tunnel 2 | 3.9 s |
| 2 | 23.6 s | 39.3 s | 78 | tunnel 2 | 3.1 s |
| 3 | 21.6 s | 37.8 s | 75 | tunnel 2 | 2.8 s |

- **Median outage 39.3 s**, against 41.3 s in M3: over six runs in two
  sessions the outage was 37.8 to 45.8 s, and detection 21.5 to 29.3 s.
- Failback lost no probes and BGP came back within 4 s each time. M3's 50 s
  failback did not recur. The strongSwan log meant to explain it came back
  empty in all three runs: the script filtered on a message prefix that
  charon-systemd does not write. The filter now uses the journal field
  instead, and on 6 December it captured every run.
- AWS's telemetry showed tunnel 1 down 43 to 96 s after the cut, and up
  again 32 to 73 s after the restore.

**Measured, 6 December 2026: the slow failback explained and fixed.** Three
runs as deployed
([m4-failover-2026-12-06T0117Z](docs/results/m4-failover-2026-12-06T0117Z.md)),
then three with one router setting changed
([m4-failover-2026-12-06T0131Z](docs/results/m4-failover-2026-12-06T0131Z.md)):

| Runs | Median outage | BGP up after restore | Lost on failback |
|---|---|---|---|
| as deployed | 43.3 s | 4.6, **46.8**, 7.0 s | 0 |
| `timers connect 5` | 35.3 s | 0.5, 0.9, 0.5 s | 0 |

- The slow failback came back in run 2. The strongSwan log, captured this
  time, shows IPsec re-established within 0.1 s of the restore in every
  run, so the delay was not the tunnel.
- The router's bgpd log
  ([m4-failover-2026-12-06-bgpd.log](docs/results/m4-failover-2026-12-06-bgpd.log))
  does explain it. In run 2 the session came up 121.0 s after it went down,
  which is FRR's default connect-retry timer of 120 s. In runs 1 and 3 it
  came up 74 and 78 s after going down, sooner than the timer: the session
  table showed the router on port 179, so AWS had opened it. When AWS
  reopens the session first, failback is quick; when it does not, the router
  waits out its own 120 s.
- `neighbor ... timers connect 5` makes the router retry every 5 s. Set live
  on the router at 01:18:43 UTC, it brought BGP back within 0.9 s in all
  three runs. It is now in the router's configuration
  ([vpn-router.sh](infra/lab/templates/vpn-router.sh)), and on 7 December
  it held from there (below).
- The second set's median outage was 8 s shorter. The connect timer acts
  only after the restore, so I do not attribute that to it; over nine runs
  the outage is 33.3 to 45.8 s.

**Measured, 7 December 2026 (M6),** three runs with `timers connect 5` in
the router's script from boot
([m6-failover-2026-12-07T1602Z](docs/results/m6-failover-2026-12-07T1602Z.md)):
BGP up 0.9, 1.0 and 5.1 s after the restore, the last one retry interval,
and nothing lost on failback. The outage was 38.8, 45.8 and 45.8 s; over all
fifteen runs since M3 it is 33.3 to 45.8 s.

## Cost control

The full lab costs about $0.94 an hour while deployed (estimate, since M6: $0.44 plus $0.50 for the four Resolver endpoint addresses), so it never stays up. Four
independent layers make sure of it
([ADR 2](docs/adr/0002-session-only-lab-and-safety-net.md)):

1. **Scripted destroy.** `scripts/lab.sh destroy` runs `terraform destroy`,
   then fails if any billable resource with the lab's tag is left.
2. **Expiry tag.** Every resource carries `ExpiresAt`, 4 hours after deploy by
   default. Terraform rejects an expiry that is missing, past, or more than 10
   hours away.
3. **TTL reaper.** A Lambda function runs every 15 minutes and deletes the
   lab's billable resources once `ExpiresAt` has passed, or 10 hours after
   they were created, whatever the tag says. It can only delete resources
   carrying the lab's tag, and it emails what it did.
4. **Budget.** A $10 monthly budget on the lab's tag, before credits, emails at
   50%, 100% and 100% forecast. Billing data is 8 to 24 hours late, so this is
   the last resort.

**Measured, 18 November 2026.** I allocated one Elastic IP tagged with the
lab's project and an `ExpiresAt` 5 minutes ahead (18:50:52 UTC), then left it.
The next scheduled reaper run started at 19:00:33 and released it at
19:00:37.9, from the reaper's CloudWatch log: 9 min 45 s from expiry to
deletion, within the 15-minute schedule. A run with nothing to delete takes
4 to 5.5 s. The worst case for a lab is the time to the next run plus the
deletion passes.

**Measured, 24 November 2026 (M5): a full lab left to the reaper.** The lab
was deployed with `ExpiresAt` 01:10:00 UTC and nobody destroyed it. A
watcher listed the billable resources every minute, and the reaper's log
gives its side:

| Time (UTC) | Billable resources | Event |
|---|---|---|
| 01:10:00 | 29 | expiry |
| 01:15:33 | 29 | first reaper run after expiry starts |
| 01:16:31 | 9 | deletions under way |
| 01:18:38 | 2 | 27 of 29 gone, 8.6 min after expiry |
| 01:24:18 | 2 | run ends after 26 passes: the NLB and one Elastic IP remain |
| 01:30, 01:45 | 2 | the next runs delete nothing |
| 01:56 | 2 | 45 min after expiry: manual `lab.sh destroy` |
| 02:00:07 | 0 | 272 resources destroyed; a direct check finds nothing left |

**The safety net failed this test.** Two gaps, both now fixed:

- The NLB could not be deleted while the PrivateLink endpoint service still
  fronted it (`ResourceInUse` on every pass). The reaper now deletes an
  expired NLB's endpoint services first.
- The VPN router's Elastic IP sits on the router's own network interface,
  which outlives the instance, so the address stayed associated and the
  reaper skipped it. An expired address on an interface attached to nothing
  is now disassociated and released.

The fix needed two new actions in both the reaper's policy and the account's
permissions boundary. The IAM policy simulator allows them on resources with
the lab's tag and refuses them otherwise. A targeted test at 02:49 UTC
recreated both cases, an NLB behind an endpoint service and an Elastic IP on
a detached interface, both expired: one reaper invocation deleted both in a
single 7 s pass
([reaper-targeted-2026-11-24T0249Z](docs/results/reaper-targeted-2026-11-24T0249Z.md)).
The two resources ran about 50 minutes longer than intended, about $0.03.

**Measured, 6 December 2026: the full-lab test again, passed.** The lab was
deployed with `ExpiresAt` 01:48:07 UTC and left to the reaper, with the same
watcher
([reaper-full-lab-2026-12-06T0148Z](docs/results/reaper-full-lab-2026-12-06T0148Z.md)):

| Time (UTC) | Billable resources | Event |
|---|---|---|
| 01:48:07 | 29 | expiry |
| 02:00:33 | 29 | first reaper run after expiry starts |
| 02:00:44 | 22 | the NLB, flow logs and VPN connection gone |
| 02:03:09 | | run ends after 8 passes: 23 deleted, nothing remaining, one harmless error |
| 02:03:54 | 0 | 15.8 min after expiry |

One scheduled run deleted everything, including the NLB behind the endpoint
service and the router's Elastic IP. The volumes went with their instances;
the one error was a volume already gone when the reaper reached it. The
15.8 minutes were 12.4 waiting for the schedule and 2.6 deleting, with the
last VPC endpoint finishing its own deletion 45 s after the run. Afterwards
`lab.sh destroy` removed the 268 free resources left in Terraform's state.

**Session, 24 November 2026 (M5).**

- The first `terraform apply` started at 00:10 and failed at 00:20:17 with
  `ExpiredToken`, leaving `errored.tfstate` and a stale state lock. The
  scripts ran on credentials exported from an `aws login` profile, which
  expired within about 15 minutes. I released the lock, pushed the saved
  state, waited for the VPN connection AWS had finished creating, untainted
  it and applied the remaining 26 resources by 00:23:14. Terraform and
  boto3 now use the profile directly and refresh it themselves
  (`botocore[crt]`), and nothing exports credentials.
- The lab was up from 00:10 to 01:18 UTC, and the NLB and Elastic IP until
  about 02:00. The estimate is about $0.70; $0.549 was billed.

**Session, 7 December 2026 (M6).**

- 14:05 to 15:23 UTC: the targeted Resolver reaper test, twice, around the
  fix ([reaper-resolver-2026-12-07T1520Z](docs/results/reaper-resolver-2026-12-07T1520Z.md)).
- 15:31:32 first apply; 15:44:59 matrix 26 of 26 after the two fixes above;
  15:50 flow-log evidence; 16:02 failover; 16:09:16 destroy complete, 323
  resources, nothing billable left, no Resolver endpoint or hosted zone.
- The lab was up 0.6 h and the test endpoints 0.4 h. The estimate is about
  $0.70, $0.35 of it the Resolver endpoints; $0.554 was billed (see the
  connectivity matrix section).

```
$ bash scripts/lab.sh status
0 billable lab resource(s) found.
```

## Repository layout

```
infra/lab/        Terraform root for the session-only lab (modules/vpc: one dual-stack VPC)
infra/account/    always-on account resources: plan role, boundary, reaper, budget
src/reaper/       the TTL reaper Lambda function
tests/matrix.yaml connectivity matrix, the test contract
tests/unit/       unit tests (the reaper against moto, the matrix runner against a fake SSM)
scripts/          lab.sh, account and state setup, matrix, failover and evidence tools, probes, lint
docs/results/     matrix, failover, flow log and Reachability Analyzer reports from real sessions
docs/adr/         architecture decision records
docs/write-up.md  what was built, measured and learned, session by session
docs/architecture.svg  the diagram above, updated after every milestone
```

## Setting up an account

Once per account, with an administrator profile. The account must already have
the GitHub OIDC provider (`token.actions.githubusercontent.com`); this project
reads it and never creates it.

```bash
export AWS_PROFILE=<admin profile>
bash scripts/bootstrap-state.sh                         # state bucket, about $0.01 a month
ALERT_EMAIL=<address> bash scripts/account.sh apply     # boundary, plan role, reaper, budget
```

Then confirm the SNS subscription email, and activate `Project` as a cost
allocation tag in Billing (the budget filters on it; it takes up to 24 hours
to apply). For plan on pull requests, add the repository secrets
`AWS_ACCOUNT_ID` and `ALERT_EMAIL`.

## Running a lab session

```bash
bash scripts/lab.sh deploy 4     # expires in 4 hours (1-10), then runs the matrix
bash scripts/lab.sh matrix       # run the matrix again; the report goes to docs/results/
bash scripts/lab.sh failover     # cut VPN tunnel 1 three times and measure the BGP failover
bash scripts/lab.sh evidence     # run the matrix, then check every row against the flow logs
bash scripts/lab.sh reachability # Reachability Analyzer on three paths, $0.10 each
bash scripts/lab.sh status       # billable resources and their expiry
bash scripts/lab.sh extend 2     # expiry moves to 2 hours from now
bash scripts/lab.sh destroy      # destroy, then check nothing billable is left
```

Egress uses the NAT Gateway by default. `TF_VAR_egress=nat-instance bash
scripts/lab.sh deploy` switches the lab to a NAT instance; `extend` keeps
whichever is deployed.

The matrix runner sends each test host one SSM Run Command invocation. The
host runs [`scripts/matrix_probe.py`](scripts/matrix_probe.py), which tries
every TCP connection in its rows with a 5-second timeout and prints the
results as JSON. A completed handshake counts as allow; a timeout, refusal or
unreachable network counts as deny, and the reason is kept in the report.

## Running the checks locally

Needs Terraform 1.10+, Python 3.13, and optionally TFLint and ShellCheck.

```bash
pip install -r requirements-dev.txt
python -m pytest
python scripts/matrix.py validate
pip install --user -r scripts/requirements-lint.txt
bash scripts/lint.sh
```

Locally, a missing linter is skipped with a warning. In CI every linter is
required. The test and lint requirements are installed separately, because
Checkov and pytest pin conflicting versions of `packaging`.

## Decisions

- [ADR 1: Terraform, with a session-only lab root and an always-on account root](docs/adr/0001-terraform-and-module-layout.md)
- [ADR 2: Session-only lab with a layered safety net](docs/adr/0002-session-only-lab-and-safety-net.md)
- [ADR 3: A connectivity matrix as the test contract](docs/adr/0003-connectivity-matrix-as-test-contract.md)
- [ADR 4: Terraform state and GitHub access to AWS](docs/adr/0004-state-and-github-access.md)
- [ADR 5: Centralised IPv4 egress, per-VPC IPv6 egress](docs/adr/0005-centralised-ipv4-egress-per-vpc-ipv6-egress.md)
- [ADR 6: Site-to-site VPN with BGP, active/standby, and a route table per spoke](docs/adr/0006-site-to-site-vpn-with-bgp.md)
- [ADR 7: PrivateLink across an overlapping range, and flow logs as evidence](docs/adr/0007-privatelink-and-flow-log-evidence.md)
- [ADR 8: Hybrid DNS with Route 53 Resolver endpoints](docs/adr/0008-hybrid-dns-with-resolver-endpoints.md)

## Licence

[MIT](LICENSE)
