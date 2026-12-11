# Highly Available Web App That Survives a Data Center Failure

A multi-tier web application on AWS that keeps serving users when a server, or a whole Availability Zone, fails. It's built entirely with CloudFormation and comes with test scripts that **measure** how it behaves during failures, instead of just assuming it works.

![Architecture diagram](docs/architecture.png)

## 1. The customer problem

> "Our app runs on one server. When it goes down, we lose sales. We need it to survive an outage without anyone being paged at 2 AM."

The goal: no single server, database or Availability Zone (AZ) whose failure takes the application down, and proof of how long recovery actually takes.

## 2. Architecture

| Layer | What's deployed | Why |
|---|---|---|
| Network | VPC across **2 AZs**: public subnets for the load balancer, private subnets for app and database | Each AZ is a separate data center. Losing one leaves the other running. |
| Entry point | **Application Load Balancer** in both AZs | Spreads traffic and stops sending requests to any instance that fails its health check |
| App tier | **Auto Scaling group** of EC2 instances (min 2, one per AZ, max 4) | Replaces failed instances automatically and adds capacity under load |
| Data tier | **RDS MySQL Multi-AZ** | A synchronous standby in the second AZ takes over automatically if the primary fails |
| Secrets | Database password **created and stored by RDS in Secrets Manager** | No password in code, templates or user data |
| Monitoring | **CloudWatch** dashboard and alarms, **SNS** email alerts, RDS failover event notifications | Someone finds out when something breaks, and the dashboard shows what happened |

Each instance answers requests with JSON showing which **instance**, **AZ** and **database host** handled it. That makes failures and failovers visible in the test results.

## 3. Design decisions and trade-offs

| Decision | Alternative | Why I chose it |
|---|---|---|
| **Application Load Balancer** | Network Load Balancer | HTTP app, so layer 7 health checks and routing are more useful than raw TCP performance |
| **Health check does not touch the database** (`/health.php`) | Health check that queries the database | During a database failover, a database-aware health check would mark every instance unhealthy and Auto Scaling would start replacing perfectly good servers. Instance health and database health are separate problems. |
| **No NAT gateway.** S3 gateway endpoint (free) plus a Secrets Manager interface endpoint | NAT gateway | Private instances have no route to the internet at all. That's smaller attack surface, and a lower cost than NAT's hourly charge plus data processing. Amazon Linux 2023 package repositories are served from S3, so the gateway endpoint covers OS packages. |
| **RDS Multi-AZ (instance)** | Multi-AZ DB cluster, or Aurora | The simplest way to get automatic failover. A Multi-AZ DB cluster or Aurora fails over faster and adds readable standbys, at higher cost. |
| **RDS-managed master password** | Password as a template parameter | The password never appears in the template, the console or the instance user data |
| **IMDSv2 required** on every instance | IMDSv1 allowed | Blocks the SSRF-to-credentials attack path behind the 2019 Capital One breach |
| **Target tracking on 50% CPU** | Step scaling, or scheduled scaling | One number to reason about. AWS creates and manages the alarms. |
| **`DeletionPolicy: Delete`** on the database | `Snapshot` | This is a short-lived test environment. In production it would be `Snapshot` with deletion protection on. |

## 4. Security controls

- **Security groups chained by reference:** internet → ALB on port 80 only. App instances accept traffic only from the ALB's security group, and the database only from the app's security group.
- **Private subnets with no internet route**, so app servers and the database can't be reached from, or reach, the internet directly.
- **Least-privilege IAM:** the instance role can read exactly one secret, the database password, and nothing else.
- **Encryption at rest** on the database and instance volumes. Database connections use TLS.
- **IMDSv2 only**, enforced in the launch template.
- No SSH, no key pairs, no inbound management ports.

## 5. Test results

Each test runs the [probe script](scripts/probe.ps1) in a second window. It calls the app every second and records exactly what a user would have seen.

| Test | How | Result |
|---|---|---|
| **1. App server failure** | Terminate one EC2 instance ([script](scripts/test-instance-kill.ps1)) | Replaced and healthy after **[X] seconds**. Failed requests: **[X]** |
| **2. Database AZ failure** | Force an RDS Multi-AZ failover ([script](scripts/test-db-failover.ps1)) | User-facing outage: **[X] seconds** ([X] failed requests). Primary moved from **[AZ]** to **[AZ]** |
| **3. Traffic spike** | CPU-heavy load from 12 workers ([script](scripts/load-test.ps1)) | Scaled from 2 to **[X]** instances in **[X] minutes**, then back to 2 |

<!-- Add your screenshots to docs/ and link them here, e.g.:
![Probe output during failover](docs/failover-probe.png)
![Dashboard during load test](docs/dashboard-scaling.png)
-->

**What I learned:** [1–3 sentences. For example: what surprised you about the failover time, or what you'd change after seeing the results.]

## 6. Cost

Approximate us-east-1 on-demand prices. Check the [AWS Pricing Calculator](https://calculator.aws/) for current figures.

| Resource | Approx. cost per hour |
|---|---|
| RDS db.t3.micro Multi-AZ + 20 GB storage | ~$0.04 |
| Application Load Balancer (+ its public IPs) | ~$0.03 |
| 2 × EC2 t3.micro | ~$0.02 |
| Secrets Manager interface endpoint (2 AZs) | ~$0.02 |
| **Total** | **~$0.10/hour, or about $0.30 for a 3-hour test session** |

Running it around the clock would be roughly $75 a month. **I deployed it, ran the tests and deleted it the same day.**

How I'd reduce cost in production: Savings Plans or Reserved Instances for the steady baseline, Graviton (ARM) instance types, and scaling the minimum down outside business hours if the business allows.

## 7. What I'd do differently in production

- **HTTPS** with an ACM certificate on the load balancer, and redirect HTTP to HTTPS
- **AWS WAF** on the load balancer
- Verify the database's TLS certificate against the RDS CA bundle (this demo encrypts but doesn't verify)
- Read the secret at connection time with caching, so the app survives **automatic password rotation**
- **Session Manager** endpoints for admin access, still with no SSH
- Database: Multi-AZ DB cluster or Aurora for faster failover, longer backup retention, deletion protection, and snapshot on delete
- Application logs shipped to CloudWatch Logs, and deployments through a CI/CD pipeline instead of a manual run

## How to run it yourself

**You need:** an AWS account, the [AWS CLI](https://aws.amazon.com/cli/) configured (`aws configure`), and PowerShell. **Set an AWS Budget alarm first.**

```powershell
# 1. Deploy (about 20-25 minutes, mostly the Multi-AZ database)
.\scripts\deploy.ps1 -AlertEmail you@example.com

# 2. In a second window, start recording what users see
.\scripts\probe.ps1 -Url http://<AppUrl from step 1>/

# 3. In the first window, run a test
.\scripts\test-instance-kill.ps1
.\scripts\test-db-failover.ps1
.\scripts\load-test.ps1

# 4. Delete everything when you're done
.\scripts\teardown.ps1
```

Each probe run saves a CSV in `results/`. Press Ctrl+C in the probe window to stop it and see the summary.

### Troubleshooting

If the deploy script says instances never became healthy, look at an instance's boot log:

```powershell
aws ec2 get-console-output --instance-id <id> --latest --output text
```

The usual cause is the instance not reaching the package repositories or Secrets Manager. Check that both VPC endpoints were created.

## Repository layout

```
cloudformation/ha-web-app.yaml   The whole environment as code
scripts/                         Deploy, test, probe and teardown (PowerShell)
docs/                            Architecture diagram (+ your screenshots)
results/                         Probe CSVs from your test runs
```
