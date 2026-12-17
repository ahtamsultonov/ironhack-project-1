# Project 1: the Voting App on three AWS servers

This is the repository of Project 1 of the Ironhack DevOps and Cloud Engineering bootcamp. **Fork it and work in your fork.** The brief, with everything you must build, is in the course.

## What is here

| Path | What it is |
|------|------------|
| `vote/`, `worker/`, `result/` | The application: five services in three languages (Redis and PostgreSQL are the other two). **You may not change this code.** You configure it from the outside |
| `terraform/` | Your infrastructure. `providers.tf` and `variables.tf` are given because the teardown proof relies on them. The other files are yours |
| `deploy.sh` | Your deployment script. It only has a few lines of advice |
| `systemd/` | Your unit files, one per service |
| `verify-teardown.sh` | After your `terraform destroy`, it proves nothing that bills is left in AWS |
| `.lab/handle.sh` | Prints your handle (your IAM user name in lowercase). Terraform and the teardown proof use it. **Do not delete it** |

## Your own README

# Voting App on Three AWS Servers

A distributed voting application deployed on three AWS EC2 servers using Terraform, Ubuntu, Redis, PostgreSQL, and systemd.

The infrastructure is provisioned with Terraform, and application deployment is automated using a Bash script (`deploy.sh`).

The application demonstrates how a vote travels through three separate server layers:

![Voting App AWS Architecture](docs/AWS%20Voting%20App%20Architecture%20Diagram.png)

## Team

- **Student:** Akhtam Sultonov
- **Handle:** `akhtam`
- **Project:** Individual project

## Architecture

The project uses one AWS VPC containing three subnets and three EC2 instances.

### Three-server architecture

| Server | Responsibility | Subnet | Public IP | Instance type |
|---|---|---|---|---|
| Web server | Vote and Result applications | Public | Yes | t3.small |
| Worker server | .NET Worker application | Private | No | t3.medium |
| Data server | Redis and PostgreSQL | Private | No | t3.small |

Each server has a specific responsibility:

- **Web server:** Receives user requests and displays voting results.
- **Worker server:** Processes votes received from Redis and saves them to PostgreSQL.
- **Data server:** Hosts Redis and PostgreSQL.

Redis and PostgreSQL share the data server to reduce infrastructure complexity and cost.

### Network design

| Component | Configuration |
|---|---|
| VPC | `10.0.0.0/16` |
| Public subnet | `10.0.1.0/24` |
| Private app subnet | `10.0.11.0/24` |
| Private data subnet | `10.0.12.0/24` |
| Internet Gateway | Internet access for the public subnet |
| NAT Gateway | Outbound internet access for private servers |
| Public route table | Default route through Internet Gateway |
| Private route table | Default route through NAT Gateway |

The network provides separation between public-facing applications and private application/data services.

The worker and data servers have no public IP addresses.

### Security groups

Security groups control communication between the servers.

| Security group | Allowed traffic |
|---|---|
| Web | HTTP 80, Result 8080, SSH restricted to administrator IP |
| Worker | SSH through the web server; required outbound connections |
| Data | Redis 6379 and PostgreSQL 5432 from web and worker security groups; SSH through the web server |

Additional security measures:

- IMDSv2 is required on EC2 instances.
- SSH access is restricted.
- Private services are not exposed directly to the internet.
- Private server access uses the web server as a jump host.
- Security-group references are used for internal communication.

## Application services

The application consists of three application services and two data services.

| Component | Server | Port | Responsibility |
|---|---|---:|---|
| Vote | Web | 80 | Accepts votes |
| Result | Web | 8080 | Displays voting results |
| Worker | Worker | — | Processes votes |
| Redis | Data | 6379 | Temporarily stores votes |
| PostgreSQL | Data | 5432 | Stores processed votes |

### How the application works

1. A user opens the Vote application and submits a vote.
2. The Vote application sends the vote to Redis.
3. The Worker retrieves the vote from Redis.
4. The Worker writes the vote into PostgreSQL.
5. The Result application retrieves voting information from PostgreSQL.
6. The browser displays the updated voting percentages.

## Infrastructure as Code — Terraform

Terraform manages the AWS infrastructure.

The configuration includes:

- AWS provider and variables.
- VPC and subnet configuration.
- Internet Gateway and NAT Gateway.
- Public and private route tables.
- Security groups.
- EC2 key pair.
- Three EC2 instances.
- Terraform outputs.

### Provision infrastructure

From the project root:

```bash
cd terraform
terraform init
terraform validate
terraform plan
terraform apply
```

Check the infrastructure outputs:

```bash
terraform output
```

Get the web server public IP:

```bash
terraform output -raw web_public_ip
```

Return to the project root:

```bash
cd ..
```

### Terraform remote state

The project uses an S3 backend for remote Terraform state.

The backend configuration uses:

- S3 bucket storage.
- State versioning.
- Server-side encryption.
- S3 lock file with `use_lockfile = true`.

The state bucket is created separately and is not deleted by `terraform destroy`.

## Requirements

Before deployment, make sure you have:

- AWS account and configured AWS CLI credentials.
- Terraform installed.
- SSH.
- Git.
- `curl`.
- `tar`.
- Linux environment.

Verify AWS credentials:

```bash
aws sts get-caller-identity
```

## Deployment

The project uses `deploy.sh` to automate application deployment across all three servers.

### 1. Prepare the database password

The database password is stored locally in:

```text
.secrets/db_password
```

The file is excluded from Git.

Create the password if it does not already exist:

```bash
mkdir -p .secrets
chmod 700 .secrets
openssl rand -hex 32 > .secrets/db_password
chmod 600 .secrets/db_password
```

### 2. Run the deployment script

From the project root:

```bash
./deploy.sh
```

The script performs deployment in three stages.

**Stage 1 — Data server**

- Connects to the data server.
- Configures Redis.
- Configures PostgreSQL.
- Sets the database password.
- Verifies Redis and PostgreSQL availability.

**Stage 2 — Worker server**

- Connects to the worker server.
- Prepares the application directory.
- Copies the Worker source code.
- Builds and publishes the .NET application.
- Installs `worker.service`.
- Starts the Worker service.

**Stage 3 — Web server**

- Connects to the web server.
- Installs Python dependencies for Vote.
- Installs Node.js dependencies for Result.
- Configures application environment files.
- Installs `vote.service` and `result.service`.
- Starts both services.

The script uses Terraform outputs to retrieve server IP addresses instead of manually entering them.

It also uses strict Bash execution:

```bash
set -euo pipefail
```

This helps stop deployment when a command fails.

## systemd service management

All three application services run under systemd.

The unit files are stored in the `systemd/` directory.

```text
systemd/
├── vote.service
├── worker.service
└── result.service
```

systemd provides:

- Automatic startup.
- Service monitoring.
- Automatic restart on failure.
- Centralized service logs.

Check service status:

```bash
sudo systemctl status vote
sudo systemctl status worker
sudo systemctl status result
```

Check whether all services are active:

```bash
systemctl is-active vote worker result
```

View Worker logs:

```bash
sudo journalctl -u worker -n 30 --no-pager
```

## SSH access to private servers

The deployment script generates an SSH configuration file named:

```text
ssh_config
```

It allows access to private servers through the web server using SSH ProxyJump.

Inspect the generated configuration:

```bash
cat ssh_config
```

This avoids manually connecting to private IP addresses and keeps the local SSH configuration separate.

The generated SSH configuration is excluded from Git.

## Application verification

After successful deployment, retrieve the public IP:

```bash
terraform -chdir=terraform output -raw web_public_ip
```

Open the applications:

| Application | URL |
|---|---|
| Vote | `http://WEB_PUBLIC_IP` |
| Result | `http://WEB_PUBLIC_IP:8080` |

Replace `WEB_PUBLIC_IP` with the actual Terraform output.

### Check HTTP connectivity

Run on the web server:

```bash
curl -I http://localhost/
curl -I http://localhost:8080/
```

Both applications should respond successfully.

### End-to-end testing

The complete application flow was tested:

1. Opened the Vote application.
2. Submitted votes for Cats and Dogs.
3. Verified that the Worker processed votes.
4. Verified that votes were stored in PostgreSQL.
5. Opened the Result application.
6. Confirmed that the voting percentages were updated.

**Verified result:**

| Option | Result |
|---|---:|
| Cats | 40% |
| Dogs | 60% |

This confirmed that the complete voting flow worked across all three servers.

## Reboot verification

The application services are managed by systemd and are configured to start automatically.

Each server was tested with a reboot.

After rebooting, service status can be checked using:

```bash
systemctl is-active vote worker result
```

The expected result is that all three services return:

```text
active
active
active
```

## Teardown and cleanup

After completing the project, all Terraform-managed AWS resources were destroyed.

Run:

```bash
cd terraform
terraform destroy
cd ..
```

Then verify cleanup:

```bash
./verify-teardown.sh
```

**Final result:**

```text
TEARDOWN VERIFIED (11/11)
```

Terraform destroyed 22 resources, and the teardown verification passed all 11 checks.

The separately created S3 state bucket is not removed by Terraform destroy.

## Important implementation decisions

### Three servers instead of five

Redis and PostgreSQL share the data server.

This reduces the number of EC2 instances and keeps the project simpler and more cost-effective.

For a production environment, I would consider separating Redis and PostgreSQL because they have different resource requirements and failure considerations.

### Private subnets for worker and data servers

The worker and data servers do not need direct inbound internet access.

Keeping them private reduces their exposure and improves network security.

### Terraform for infrastructure management

Terraform makes the infrastructure reproducible and allows AWS resources to be managed through configuration files.

### systemd instead of manual background processes

systemd provides reliable service management, automatic startup, and restart handling.

### Automated deployment

The `deploy.sh` script avoids repeating manual installation and configuration commands across the three servers.

It also retrieves current server addresses from Terraform outputs, reducing problems caused by changing IP addresses after rebuilding infrastructure.

### Secrets outside Git

Database credentials and SSH private keys are kept outside the repository to prevent sensitive information from being committed.

## Challenges and solutions

| Challenge | What happened | Solution |
|---|---|---|
| SSH connectivity | SSH connections timed out because of incorrect security-group rules | Corrected the security-group configuration |
| EC2 provisioning | The selected instance type was unavailable in one availability zone | Adjusted the availability-zone configuration |
| Package installation | Some packages could not be located on fresh servers | Updated package lists before installation |
| Redis connectivity | Redis rejected connections because of protected mode | Corrected Redis access configuration and restricted access through security groups |
| Worker connection | Worker used an outdated private IP after infrastructure changes | Retrieved the current data-server IP from Terraform outputs |
| Result application | Result was not available on the expected port | Configured the application to use port 8080 |
| Application service management | Manual startup was repetitive and unreliable | Created systemd unit files |
| Deployment complexity | Manual deployment required many repeated steps | Automated deployment with `deploy.sh` |

## Looking back: What did not go as planned and what I would do differently

### What did not go as planned

The project involved several troubleshooting steps.

- Incorrect security-group rules initially prevented SSH access.
- An availability-zone and instance-type compatibility issue interrupted EC2 provisioning.
- Redis configuration initially prevented application connections.
- Rebuilding infrastructure changed private IP addresses and caused the Worker to use an outdated address.
- The Result application initially did not listen on the expected port.
- Manually configuring multiple servers required repetitive commands and increased the possibility of mistakes.

### How I fixed these problems

- Corrected the security-group rules and SSH configuration.
- Adjusted the infrastructure configuration for EC2 provisioning.
- Updated Redis configuration and restricted access using security groups.
- Used Terraform outputs to retrieve current private IP addresses.
- Configured the Result application to listen on port 8080.
- Created `deploy.sh` to automate server preparation, application deployment, and service configuration.
- Used systemd to manage application startup and restarts.

### What I would do differently next time

1. **Plan the infrastructure before provisioning:** Define the network architecture, subnet ranges, routing, and security-group rules before creating AWS resources.
2. **Automate earlier:** Develop the deployment script earlier instead of relying on repeated manual installation steps.
3. **Test each layer separately:** Verify networking, Redis, PostgreSQL, and individual applications before testing the complete voting flow.
4. **Improve database security:** Create a dedicated PostgreSQL application user instead of using the default `postgres` superuser.
5. **Improve secrets management:** Consider AWS Secrets Manager for centrally managing application credentials.
6. **Add monitoring and logging:** Use centralized logging, monitoring, and health checks to identify failures faster.
7. **Consider production requirements:** Add backups, high availability, and stronger failure recovery mechanisms.

### Main lesson learned

The biggest lesson from this project was that deploying an application is not only about making the application code work.

Networking, infrastructure, security, database connectivity, service management, automation, and testing must work together.

By completing this project, I gained practical experience in building AWS infrastructure with Terraform, configuring Linux servers, deploying applications with systemd, automating deployment with Bash, and verifying a complete distributed application.

## Repository structure

```text
ironhack-project-1/
│
├── terraform/
│   ├── providers.tf
│   ├── variables.tf
│   ├── network.tf
│   ├── security.tf
│   ├── keypair.tf
│   ├── servers.tf
│   └── outputs.tf
│
├── systemd/
│   ├── vote.service
│   ├── worker.service
│   └── result.service
│
├── vote/
├── worker/
├── result/
│
├── deploy.sh
├── verify-teardown.sh
├── .gitignore
├── README.md
└── notes.md
```

## Final project status

- [x] Terraform infrastructure created.
- [x] VPC and public/private subnets configured.
- [x] Internet Gateway and NAT Gateway configured.
- [x] Security groups configured.
- [x] Three EC2 servers provisioned.
- [x] Redis and PostgreSQL configured.
- [x] Vote, Worker, and Result deployed.
- [x] systemd services configured.
- [x] Deployment automated with `deploy.sh`.
- [x] End-to-end voting flow tested successfully.
- [x] Reboot and service verification completed.
- [x] README and project notes finalized.
- [x] Git changes committed and pushed.
- [x] Terraform infrastructure destroyed.
- [x] Teardown verification passed (11/11).

## Possible future improvements

- Dedicated PostgreSQL application user and database.
- Centralized monitoring and logging.
- Improved high availability.
- Automated backups and recovery.
- Review and address application dependency security warnings.
- More comprehensive automated deployment tests.
