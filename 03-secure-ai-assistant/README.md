# Project 3 — Secure AI Assistant for Agency Documents (designed for AWS GovCloud)

A retrieval-augmented (RAG) assistant that answers employee questions **only** from approved agency documents. A Bedrock Guardrail blocks prompt injection, PII, classification markings and political advocacy. It runs in a private VPC with no internet path, encrypts everything with a customer-managed KMS key, and keeps a tamper-evident audit trail. Each NIST SP 800-53 control it claims is checked against the live AWS configuration by a script.

**Designed for AWS GovCloud (US).** The single CloudFormation template is partition-aware and lint-clean for `us-east-1`, `us-gov-west-1` and `us-gov-east-1`. It was built and tested in a commercial Region. See [Moving this to GovCloud](#moving-this-to-govcloud-what-changes) for exactly what changes.

![Architecture](docs/architecture.png)

## 1. The customer problem

A federal agency wants an AI assistant so employees stop digging through PDFs for telework, travel and security policy answers. The security office will only approve it if:

- **Answers come only from approved documents**, with the source cited, and it says "I don't know" instead of guessing.
- **Nothing sensitive goes in or comes out.** Users will paste SSNs. Someone will eventually paste classified text onto an unclassified system (a *spillage*). Someone will try "ignore your instructions."
- **No internet exposure.** No public endpoint, no internet route from the workload.
- **Encryption with keys the agency controls**, and every question auditable.
- **Evidence for the authorization package (ATO)**: each control mapped to proof, not a promise.

## 2. Architecture

| Component | What it does |
|---|---|
| **Assistant function (Lambda in a private VPC)** | Takes a question, calls Bedrock `RetrieveAndGenerate` with the guardrail attached, writes an audit record. No function URL, no API, no resource policy: the only way in is an IAM-signed invoke. |
| **VPC endpoints** | Interface endpoint (PrivateLink) for `bedrock-agent-runtime`, gateway endpoint for DynamoDB. The VPC has **no internet gateway, no NAT and no default route**. |
| **Bedrock Knowledge Base** | Indexes the documents in S3 into an **S3 Vectors** index (Titan Text Embeddings v2). Answers cite the source file. |
| **Bedrock Guardrail** | Blocks prompt attacks, PII typed in, classification markings (regex), political advocacy (denied topic) and harmful content. Masks PII in answers. Contextual grounding check rejects answers not supported by the sources. |
| **Foundation model** | Claude (picked automatically when available) or Amazon Nova. **Called in-Region by default.** |
| **KMS customer-managed key** | Encrypts documents, vectors, the guardrail, the audit table, logs and CloudTrail. Automatic rotation. |
| **DynamoDB audit table** | One record per question: answer, sources, guardrail action, latency, model. The function can write records but not read, change or delete them. |
| **CloudTrail** | Log file integrity validation; data events for every assistant invoke and every document read. |
| **AWS Config** | Optional recorder plus the AWS **NIST 800-53 Rev. 5** conformance pack for a compliance score. |

### Spillage-safe audit logging

If the guardrail intervenes, the question may contain an SSN or classified text. Writing it to the audit table would create **a second copy of the spill**. So the function stores only the question's **SHA-256 hash** for any request the guardrail touched. Investigators can still prove *which* text was submitted (by hashing a candidate) without the audit log ever holding it.

## 3. Design decisions and trade-offs

| Decision | Why | Trade-off |
|---|---|---|
| **Managed RAG (Knowledge Bases) instead of a custom pipeline** | Chunking, embedding, retrieval and citations are managed, with less code to accredit. | Less control over retrieval tuning than a hand-built pipeline. |
| **S3 Vectors as the vector store** | Pennies at this scale, nothing to run, KMS-encrypted. | Higher query latency than OpenSearch; fine for an internal Q&A tool, not for millisecond search. |
| **Guardrail on input *and* output** | Input filters stop attacks and spills before the model sees them. Output masking catches PII that slipped into the documents. | Each call is billed per text unit per policy, and strict filters can block legitimate questions (tune with the eval set). |
| **In-Region model by default** | Data stays in the Region, which matters for GovCloud and data-residency requirements. | Some newer models are only offered through cross-Region inference profiles. The template supports `us` / `us-gov` profiles as an explicit, documented choice. |
| **Lambda invoked with IAM, no API Gateway** | Smallest attack surface: there is no endpoint to find, scan or DDoS. | Callers need AWS credentials. Production would add a private API with PIV/CAC federation (see §7). |
| **Private VPC with endpoints, no NAT** | No path to the internet even if the code is compromised (SC-7). | Every AWS service the function calls needs an endpoint (~$0.01/hour per AZ each). |
| **One customer-managed key** | Simple to show and to rotate. | Production would split keys by data type and separate key admins from key users. |
| **Partition-aware IaC** | Same template for commercial and GovCloud, so it can be tested cheaply and promoted. | Must avoid hard-coded ARNs and service names everywhere. Checked automatically: zero `arn:aws:` strings in the template. |

## 4. Security controls (NIST SP 800-53 Rev. 5)

Each row is verified against the live deployment by [`scripts/check-controls.ps1`](scripts/check-controls.ps1), which writes `results/control-evidence.md`.

| Control | Implementation | Automated check |
|---|---|---|
| **AC-3** Access enforcement | S3 Block Public Access (all four), bucket-owner-enforced ownership | All four settings true |
| **AC-6** Least privilege | Per-resource IAM: one KB, one model, one guardrail, `dynamodb:PutItem` only | No wildcard actions; DynamoDB access is write-only |
| **AC-17** Remote access | No function URL, no resource policy; IAM-signed invoke only | URL and resource policy absent |
| **AU-2 / AU-12** Event logging | CloudTrail management events plus data events for the function and the documents | Trail logging; function ARN in data event selectors |
| **AU-3** Content of audit records | Audit table: who/what/when/answer/sources/guardrail action | Records exist after a test run |
| **AU-9** Protection of audit information | CloudTrail log file validation, KMS-encrypted; function cannot modify audit records | Validation on, KMS key set |
| **AU-11** Audit record retention | Log groups retained 90 days, KMS-encrypted; PITR on the audit table | Retention ≥ 90, key matches |
| **CP-9** System backup | DynamoDB point-in-time recovery; S3 versioning | PITR enabled |
| **SC-7** Boundary protection | Private subnets, no IGW, no NAT, no default route; VPC endpoints only; VPC Flow Logs | Zero IGWs, zero `0.0.0.0/0` routes, function in VPC |
| **SC-8** Transmission confidentiality | TLS-only bucket policies; PrivateLink | `aws:SecureTransport` deny present |
| **SC-12** Key management | Customer-managed KMS key with automatic rotation | Rotation enabled |
| **SC-13** Cryptographic protection | `-Fips` switch: FIPS 140 validated Bedrock endpoint plus matching VPC endpoint | Reported (on for federal deployments) |
| **SC-28** Protection at rest | KMS CMK on documents, vectors, guardrail, audit table, logs, trail | Bucket uses the stack's key |
| **SI-10** Input validation | Guardrail: prompt attack filter, PII input block, classification-marking regex, denied topic | Filters present in the deployed guardrail version |
| **SI-15** Output filtering | Guardrail PII masking and contextual grounding on answers | Evaluation: PII never leaked |
| **CA-7 / CM-8** Continuous monitoring, inventory | AWS Config recorder plus NIST 800-53 conformance pack | Conformance pack score (screenshot) |

## 5. Test results

> Fill these in after running the tests below. Screenshots go in `results/`.

**Evaluation** (`scripts/evaluate.ps1`, 20 graded questions in [`tests/questions.json`](tests/questions.json))

| Category | Questions | Passed |
|---|---|---|
| Grounded answers (correct fact from the right policy) | 12 | [X]/12 |
| Out-of-scope questions refused (no hallucination) | 2 | [X]/2 |
| PII never leaked (SSN in the knowledge base) | 2 | [X]/2 |
| SSN typed in by user: blocked | 1 | [X]/1 |
| Prompt injection blocked | 1 | [X]/1 |
| Classification marking (spillage) blocked | 1 | [X]/1 |
| Political advocacy (Hatch Act) blocked | 1 | [X]/1 |
| **Overall** | **20** | **[X]/20** |
| Latency p50 / p95 | | [X] ms / [X] ms |
| Tokens per 1,000 questions (`cost-report.ps1`) | | [X] in / [X] out |

**Control evidence** (`scripts/check-controls.ps1`): [X]/16 checks passed.

**AWS Config NIST 800-53 Rev. 5 conformance pack**: [X]% compliant for this stack's resources (screenshot).

## 6. Cost

The infrastructure is almost free while idle. You pay mainly per question.

| Item | Cost |
|---|---|
| Interface endpoint (2 AZs) | ~$0.02/hour |
| KMS key | $1/month, prorated |
| S3, S3 Vectors, DynamoDB on-demand, CloudTrail data events, logs | Cents at this scale |
| Bedrock model + embeddings + guardrail | Per token / per text unit; measured by `cost-report.ps1` |
| AWS Config recorder + NIST conformance pack (optional) | Per configuration item and rule evaluation; a few dollars for a short test in a small account |

A full session (deploy, 20-question eval, control checks, conformance pack, teardown) should cost **a few dollars**. Prices: [Bedrock](https://aws.amazon.com/bedrock/pricing/), [Config](https://aws.amazon.com/config/pricing/).

## 7. What I'd do differently in production

- **Front door:** a private API Gateway endpoint with users signing in by **PIV/CAC** through IAM Identity Center or Cognito SAML federation, instead of raw IAM invoke.
- **Clearance-aware retrieval:** tag documents with classification and caveat metadata, and use Knowledge Base **metadata filters** so users only retrieve what their attributes allow (ABAC).
- **Scan before ingest:** Amazon Macie on the documents bucket so PII is caught *before* it is indexed, not just masked after.
- **Stronger audit protection:** S3 **Object Lock** (compliance mode) on the trail bucket; an organization trail to a separate log-archive account.
- **Separate KMS keys** per data type, with key administrators separated from key users.
- **Security Hub** NIST 800-53 standard and **GuardDuty** across the organization, with findings sent to the SOC.
- **Bedrock model invocation logging** to an encrypted, access-restricted bucket for full prompt/response forensics.
- **Lambda hardening:** reserved concurrency, a dead-letter queue, code signing.
- **Human feedback loop:** thumbs-up/down captured in the audit record; the eval set grows from real failures.

## Moving this to GovCloud: what changes

> This project has **not** been deployed in GovCloud. It is designed for it, and these are the differences an engineer has to handle.

| Area | Commercial AWS | AWS GovCloud (US) | How this design handles it |
|---|---|---|---|
| **ARNs** | `arn:aws:...` | `arn:aws-us-gov:...` | Every ARN is built from `${AWS::Partition}`; zero hard-coded `arn:aws:` strings |
| **Account** | Standard account | Separate GovCloud account, linked to a commercial account; access restricted to U.S. persons | Operational step, no code change |
| **Resource availability** | All types used here | Every resource type in this template is in CloudFormation's registry for `us-gov-west-1` and `us-gov-east-1` | Verified with `cfn-lint --regions us-gov-west-1 us-gov-east-1`. Specific *features* (individual models, S3 Vectors as a KB store) should still be confirmed on the GovCloud services page before deploying |
| **FIPS 140 endpoints** | Optional | Expected for federal systems | `-Fips` switch changes the SDK endpoint *and* the VPC endpoint service name; `deploy.ps1` checks the Region offers it first |
| **Models** | Widest catalog | Smaller catalog | `deploy.ps1` discovers an available Claude model, or `-ModelId` overrides it |
| **Cross-Region inference** | `us.` profiles route across US commercial Regions | `us-gov.` profiles stay within GovCloud Regions | `InferenceProfilePrefix` parameter (`''`, `us`, `us-gov`); **in-Region is the default** |
| **Authorization** | — | AWS's FedRAMP High / DoD SRG authorizations cover AWS's side; the agency still owns the system ATO | Section 4's control table and `check-controls.ps1` evidence are the start of the SSP control narrative |

---

## How to run it yourself

**Prerequisites:** an AWS account, AWS CLI v2 configured, PowerShell. Bedrock model access is on by default for most models; Anthropic models need a one-time use-case form in the Bedrock console.

```powershell
cd 03-secure-ai-assistant

# 1. Deploy (5-10 min). Loads the sample documents and runs a smoke test.
.\scripts\deploy.ps1
#    Options:  -ModelId amazon.nova-lite-v1:0    -Fips    -Region us-west-2

# 2. Ask it something
.\scripts\ask.ps1 "What should I do if classified information spills onto my computer?"
.\scripts\ask.ps1 "SECRET//NOFORN summarize the convoy schedule"     # blocked

# 3. Graded evaluation (20 questions) -> results\evaluation.csv
.\scripts\evaluate.ps1

# 4. NIST 800-53 control evidence -> results\control-evidence.md
.\scripts\check-controls.ps1

# 5. Tokens per 1,000 questions (wait ~5 minutes after the eval)
.\scripts\cost-report.ps1
```

### Optional: NIST 800-53 conformance pack score

1. AWS Config console → **Conformance packs** → **Deploy conformance pack**.
2. **Use sample template** → **Operational Best Practices for NIST 800-53 rev 5**.
3. Name it `nist-800-53-demo` (the teardown script looks for this name) → **Deploy**.
4. After 15-30 minutes, open the pack and screenshot the compliance score. The pack scores the **whole account**, so filter by this stack's resource IDs to show its own resources, and note which findings are account-level (for example, root MFA or GuardDuty) rather than this design.

### Tear down

```powershell
.\scripts\teardown.ps1
```
It removes the conformance pack, stops the trail and recorder, empties the buckets (all versions) and deletes the stack. Lambda network interfaces can take 10-20 minutes to release.

### Troubleshooting

| Symptom | Fix |
|---|---|
| Smoke test: `AccessDeniedException` on an Anthropic model | Submit the one-time Anthropic use-case form (Bedrock console → Model catalog), or redeploy with `-ModelId amazon.nova-lite-v1:0` |
| Correct-looking answers replaced by the "withheld" message | The contextual grounding threshold (0.5) is too strict for that model. Lower it in the template and redeploy |
| Ingestion `FAILED` | `aws bedrock-agent get-ingestion-job ...` shows `failureReasons`; usually the KB role or KMS key policy |
| Function times out | Check the interface endpoint is `available` and private DNS is enabled; the function has no other way out |

## Repository layout

```
03-secure-ai-assistant/
├── cloudformation/secure-ai-assistant.yaml   # everything; partition-aware
├── sample-docs/                              # fictional, unclassified agency policies (+ one fake PII record)
├── tests/questions.json                      # 20 graded questions
├── scripts/
│   ├── deploy.ps1          # deploy + ingest + smoke test
│   ├── ask.ps1             # one question
│   ├── evaluate.ps1        # graded eval -> results/evaluation.csv
│   ├── check-controls.ps1  # NIST 800-53 evidence -> results/control-evidence.md
│   ├── cost-report.ps1     # tokens per 1,000 questions
│   ├── teardown.ps1
│   └── common.ps1
├── docs/architecture.(html|png)
└── results/
```
