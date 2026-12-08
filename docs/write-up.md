# Write-up: a hub-and-spoke network, measured

This lab builds the network a mid-sized AWS estate tends to end up with
(shared services in a hub, isolated workload spokes, a VPN to an on-premises
site, and a service published across an overlapping address range), then
tests it the way an operator would: does every connection that should work
work, does every connection that should fail fail at the right layer, how
long does a VPN failover really take, and what did it cost. It is deployed
for one session at a time and destroyed afterwards. Every number below comes
from a report in [`results/`](results/), with the time it was taken.

## What was built

| Milestone | Date | What it added |
|---|---|---|
| M1 | 18 Nov 2026 | The always-on account root: Terraform state, a plan-only GitHub role, a permissions boundary, the TTL reaper and a budget |
| M2 | 20 Nov | Four dual-stack VPCs, a Transit Gateway with a route table per attachment, centralised IPv4 egress, the connectivity matrix runner |
| M3 | 20 Nov | A two-tunnel site-to-site VPN with BGP to a simulated on-prem network (strongSwan and FRR on a t4g.micro), and a failover test |
| M4 | 23 Nov | A consumer VPC that overlaps spoke A and reaches it through PrivateLink; flow logs in S3 queried with Athena; Reachability Analyzer |
| M5 | 24 Nov | The whole lab end to end, left for the reaper to clear |
| M6 | 7 Dec | Hybrid DNS: a Route 53 private zone, unbound on the on-prem router, Resolver endpoints between them; seven matrix rows that connect by name |

Segmentation is done with Transit Gateway route tables, not security groups
alone: each spoke's table blackholes the private ranges and propagates only
the hub's more specific route, so spoke A cannot reach spoke B even if a
security group would allow it. The VPN is active/standby, steered with BGP
attributes in both directions
([ADR 6](adr/0006-site-to-site-vpn-with-bgp.md)), so a failover is one clear
move that can be timed.

## How it is tested

[`tests/matrix.yaml`](../tests/matrix.yaml) is the contract: 19 connections,
each with the expected result and, for a deny, the layer that should stop it
([ADR 3](adr/0003-connectivity-matrix-as-test-contract.md)). A runner sends
each test host one SSM Run Command, the host tries its TCP connections, and
the report compares what happened with what was expected. A deny passes only
as a deny, but a timeout looks the same whatever caused it, so from M4 the
flow logs check the layer as well: a security group deny must leave a REJECT
at the destination, a routing deny must leave no record in the destination
VPC at all ([ADR 7](adr/0007-privatelink-and-flow-log-evidence.md)).

## What was measured

**Connectivity.** Every session's matrix passed in full once the lab was
ready: 11 of 11 in M2 with each NAT option, 16 of 16 in M3, 19 of 19 in M4
and M5. Allowed connections completed in 1 to 10 ms. In M4 and M5 the flow
logs confirmed the layer of all 15 rows that stay inside the lab, with the
evidence in Athena 6.7 and 4.5 minutes after the probes. Reachability
Analyzer agreed on three paths, with one wrinkle: it reports a route that
matches a blackhole with the same code as no route at all.

**PrivateLink.** The consumer VPC uses spoke A's range, 10.1.0.0/16. Through
its interface endpoint, an address in its own range, it reached spoke A's
web service in 2 ms; a probe straight to spoke A's host address failed at
once with "No route to host", because inside the consumer that address is
local. Routing cannot connect overlapping ranges; PrivateLink does not need
to.

**VPN failover.** Fifteen runs over four sessions, cutting tunnel 1 by dropping
its traffic on the router so neither side says goodbye:

| Session | Outage (median, range) | BGP detection (range) | Failback |
|---|---|---|---|
| M3, 20 Nov | 41.3 s (39.8 to 43.3) | 21.5 to 26.5 s | no loss; BGP back in 1 to 2 s, once 50 s |
| M5, 24 Nov | 39.3 s (37.8 to 45.8) | 21.6 to 29.3 s | no loss; BGP back in 3 to 4 s |
| 6 Dec | 43.3 s (36.3 to 44.3) | 23.3 to 25.7 s | no loss; BGP back in 5 to 7 s, once 47 s |
| 6 Dec, connect timer 5 s | 35.3 s (33.3 to 36.8) | 21.7 to 23.9 s | no loss; BGP back in under 1 s |
| M6, 7 Dec, timer from boot | 45.8 s (38.8 to 45.8) | 21.2 to 29.2 s | no loss; BGP back in 1 to 5 s |

Detection is AWS's 30 s BGP hold timer less the time since the last
keepalive; AWS does not offer BFD on VPN tunnels, so that is the floor. The
outage runs about 17 s past detection, which I read as the Transit Gateway's
own hold timer and route propagation for the return path. AWS's tunnel
status lagged the data path by 40 to 100 s, so it is no use for timing a
failover.

The slow failback, 50 s in M3, came back on 6 December at 47 s. IPsec was up
within 0.1 s of the restore every time; the router's BGP log showed the
session coming up exactly 121 s after it went down, FRR's default
connect-retry timer. Usually AWS reopens the session first and failback is
quick; when it does not, the router waits out its own 120 s. Retrying every
5 s brought BGP back in under a second in all three runs that followed,
and within one retry, 5.1 s at most, in the three on 7 December, with the
setting in the router's script from boot.

## What went wrong

Most of what this lab taught came from things that failed.

- **NAT switch, M2.** Moving a running lab from the NAT Gateway to a NAT
  instance failed once on a race between releasing the Elastic IP and
  deleting the gateway's interface. It also cut SSM, since the test hosts
  reached it through that egress: changing the egress changes the
  management plane too.
- **A second apply would have broken the router, M3 to M4.** A re-plan in M4
  showed that any further apply, such as extending a session, would have
  turned source/destination checking back on for the VPN router, which then
  stops forwarding. Fixed before it was ever hit.
- **Destroy blocked by evidence, M4.** AWS will not delete a Reachability
  Analyzer path that still has analyses. The evidence script now deletes its
  analyses when it has written the report.
- **Credentials that expired mid-apply, M5.** The scripts exported
  short-lived credentials from an `aws login` profile; they expired after
  about 15 minutes, ten minutes into the apply. Terraform left `errored.tfstate` and a lock. Recovery was a
  force-unlock, a state push, waiting for the VPN AWS had finished creating,
  and an untaint. Now nothing exports credentials: Terraform and boto3 read
  the profile and refresh it themselves.
- **BGP up, no routes, M5.** Both sessions came up while Terraform was still
  associating the VPN attachment with its route table. AWS then advertised
  nothing on either session, though it reported both tunnels UP, and the
  three VPN rows failed twice. A soft refresh did nothing; a hard reset
  brought both routes in 12 s. The readiness check now waits for routes, not
  just an Established session, and resets once after 120 s of silence.
- **The safety net missed two resources, M5.** See below.

## The safety net

A lab that costs about $0.44 an hour must not be forgotten. Four layers
guard it ([ADR 2](adr/0002-session-only-lab-and-safety-net.md)): a scripted
destroy that fails if anything billable is left, an `ExpiresAt` tag on every
resource, a reaper Lambda that deletes expired resources every 15 minutes,
and a budget.

M1 tested the reaper on a single Elastic IP: deleted 9 min 45 s after
expiry. M5 tested it on the whole lab. It deleted 27 of 29 billable
resources within 8.6 minutes of expiry, and then nothing more:

- the NLB, because AWS will not delete one that still fronts a PrivateLink
  endpoint service, and the reaper did not delete endpoint services;
- the VPN router's Elastic IP, because it sits on a network interface that
  outlives the instance, and the reaper skipped any address still
  associated.

After 45 minutes I destroyed the rest by hand, as planned. The fix deletes an
expired NLB's endpoint services first, and releases an expired address whose
interface is attached to nothing. It needed new actions in the reaper's
policy and in the permissions boundary as well, which only the plan
revealed. A targeted test recreated both cases against real AWS, and one
reaper run deleted both in 7 s. On 6 December the full test ran again: a
whole lab, left alone past its expiry, was cleared by one scheduled reaper
run, the last resource gone 15.8 min after expiry, 12.4 of them waiting for
the schedule.

The lesson is about tests more than reapers: the unit tests ran against
moto, which never refused to delete a load balancer. Only the real account
did.

M6 took that lesson first. Before deploying hybrid DNS, one expired
Resolver endpoint with an associated forwarding rule was left to the reaper
in a throwaway VPC. The order worked (disassociate, delete the rule, delete
the endpoint), but the endpoint then stopped in `ACTION_NEEDED`, still
billed, while the reaper reported it deleted. CloudTrail showed why: Route
53 Resolver deletes an endpoint's network interfaces with the caller's own
credentials, and the reaper could not delete network interfaces. Neither
moto nor the documentation shows this. The reaper and the boundary now
allow it only when an AWS service makes the call, and a second fixture went
in one run
([reaper-resolver-2026-12-07T1520Z](results/reaper-resolver-2026-12-07T1520Z.md)).

The M6 session then failed twice before passing. EC2 refused six security
group rules over an apostrophe in their descriptions, which validate and
plan do not check. Then four of the seven DNS rows failed: unbound had never
started, because Ubuntu's default configuration wants a DNSSEC root key
from a package the router does not install. The matrix's wait had checked
tunnels and BGP, which were fine; it now also waits for the router's setup
to finish, and fails with the router's log if it stopped. The matrix design
held: a `routing` deny whose name did not resolve failed with the others
rather than passing as a deny.

## What it cost

| Session | Lab up | Estimate | Billed (before credits) |
|---|---|---|---|
| M1, 18 Nov | under 1 h, one Elastic IP | ~$0.01 | $0.002 |
| M2 and M3, 20 Nov | 0.3 h and 0.5 h | ~$0.83 | $0.279 |
| M4, 23 Nov | 0.5 h | ~$0.50 | $0.203 |
| M5, 24 Nov | 1.1 h, two resources 1.8 h | ~$0.70 | $0.549 |
| November | | ~$2.04 | $1.033 |
| Reaper rerun, 6 Dec | 1.2 h | ~$0.60 | $0.671 |
| M6, 7 Dec | 0.6 h, test endpoints 0.4 h | ~$0.70 | $0.554 |

All of it was covered by AWS credits. Every November session came in at
half the estimate or less; the 6 December reaper test came in about 12%
over, most of it the Transit Gateway, NAT and VPN hours that ran until the
reaper's run ended. M6 came in under, at $0.554, but $0.295 of it was the
Resolver endpoints' network interfaces, which AWS bills without the lab's
tag: a cost view filtered on the tag would have shown $0.256.

Two things in the bill still do not add up. Transit Gateway
attachment-hours were about half or less of what the attachments that ran
suggest on November's three lab days; on 6 December they were 4 against
about 4.8, and on 7 December none were billed at all, though the
Transit Gateway's data processing was. And public IPv4 time is billed without
the lab's tag, though the lab's only public addresses are two tagged
Elastic IPs: 1.17 h on 6 December, about one address for the VPN
connection's lifetime. The VPN connection's own outside addresses are the
likeliest source, but there are two of them, so it is not confirmed.
Querying the bill costs too: Cost Explorer's API charges $0.01 a request,
and 20 of them added $0.20 on 6 December, outside the lab's tag. Its
finest free granularity is a day, so each session runs on its own UTC day
to be billed on its own.

## Notes

- The M5 session ran with the M4 stage, so its reports carry the `m4-`
  prefix. The two failed matrix runs are kept with the passing one.
- The strongSwan log, meant to explain M3's one slow failback, came back
  empty in M5: the script filtered on a prefix charon-systemd does not
  write. The filter now uses the journal field, and on 6 December it
  captured every run.
