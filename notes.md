# Project 1 — Voting App: Development Notes

## Day 1 — Infrastructure with Terraform

### What I built

- Created an AWS VPC with CIDR `10.0.0.0/16`.
- Created one public subnet and two private subnets.
- Configured an Internet Gateway for public internet access.
- Configured a NAT Gateway so private instances can access the internet.
- Created three EC2 instances:
  - **Web server:** public subnet, `t3.small`
  - **Worker server:** private app subnet, `t3.medium`
  - **Data server:** private data subnet, `t3.small`
- Used Ubuntu 24.04 LTS.
- Enabled IMDSv2 by requiring instance metadata tokens.
- Created an SSH key pair with Terraform.
- Added Terraform outputs for public and private IP addresses.

### Security groups

- **Web:** ports 80 and 8080 from the internet; SSH port 22 from my IP.
- **Worker:** SSH port 22 only from the web security group.
- **Data:** Redis 6379 and PostgreSQL 5432 from web and worker security groups; SSH 22 from the web security group.

### Problems and lessons

- An instance type was unavailable in the automatically selected Availability Zone. I fixed this by explicitly selecting an available zone.
- SSH initially timed out because the SSH security-group rule used port 8080 instead of port 22.
- I learned to verify actual AWS security-group rules with the AWS CLI and carefully review Terraform plans before applying changes.

## Day 2 — Networking and Data Services

### What I configured

- Created security groups for the worker and data servers.
- Used security-group references instead of private IP addresses for internal access.
- Configured remote Terraform state in an S3 bucket.
- Enabled S3 versioning, encryption and public-access blocking.
- Enabled Terraform state locking with `use_lockfile = true`.
- Migrated the local Terraform state to S3.

### Redis

- Installed Redis on the data server.
- Configured Redis to accept connections through its private IP.
- Disabled protected mode because the application does not support Redis authentication.
- Restricted Redis access through the data-server security group.

### PostgreSQL

- Installed PostgreSQL on the data server.
- Configured PostgreSQL to listen on its private IP.
- Allowed connections from the VPC using `scram-sha-256`.
- Kept the application-compatible `postgres` user and database.
- Set a strong database password and stored it outside the repository.

### Problems and lessons

- Redis initially returned `DENIED` because protected mode blocked remote connections.
- The worker could not connect after a rebuild because the data server's private IP had changed.
- I learned to retrieve server addresses from `terraform output` instead of hardcoding them.

## Day 3 — Application Preparation and systemd

### Services

The application consists of three services:

| Service | Technology | Dependencies |
|---|---|---|
| Vote | Python | Redis |
| Worker | .NET | Redis and PostgreSQL |
| Result | Node.js | PostgreSQL |

### Server configuration

- Installed the required runtimes and dependencies.
- Configured Redis and PostgreSQL for private network communication.
- Tested the services manually before creating systemd units.
- Prepared separate Linux service users for Vote, Worker and Result.
- Configured application environment variables.

### systemd services

Created three unit files:

- `systemd/vote.service`
- `systemd/worker.service`
- `systemd/result.service`

Each service runs under its own system user rather than root.

Sensitive database credentials are stored in root-owned environment files under `/etc/votingapp/`, not in Git.

The Vote service uses `CAP_NET_BIND_SERVICE` to listen on port 80 without running as root.

### Problems and lessons

- The Result application defaults to port 4000, so I configured it to use port 8080.
- Gunicorn needed `--no-control-socket` because the Vote service user has no home directory.
- I learned how systemd manages application startup, restart behaviour and environment variables.

## Day 4 — Deployment Automation and Testing

### deploy.sh

Created `deploy.sh` to automate deployment of all three application services.

The script:

- Uses strict Bash mode: `set -euo pipefail`.
- Retrieves server IP addresses from Terraform outputs.
- Generates the SSH configuration.
- Checks SSH connectivity to the servers.
- Deploys the data services first.
- Builds and deploys the Worker service.
- Deploys the Vote and Result services.
- Configures environment files and systemd units.
- Checks service status and application HTTP responses.

### Deployment order

1. **Data server:** configure Redis and PostgreSQL.
2. **Worker server:** publish the .NET application and start `worker.service`.
3. **Web server:** configure Python and Node.js dependencies, then start `vote.service` and `result.service`.

### Security

- Application services run as separate Linux users.
- Database passwords are not stored in Git.
- Environment files are root-owned with restricted permissions.
- Private servers are accessed through the web server using SSH ProxyJump.
- Private server services are not exposed directly to the internet.

### Verification

Successfully deployed the application using:

```bash
./deploy.sh
```

Verified that all three application services were active:

```bash
systemctl is-active worker
systemctl is-active vote result
```

Verified the Vote and Result endpoints:

```bash
curl -fsS http://127.0.0.1/
curl -fsS http://127.0.0.1:8080/
```

### End-to-end test

- Opened the Vote application.
- Submitted votes.
- Confirmed that the Worker processed votes from Redis.
- Confirmed that the Result application displayed the updated vote counts from PostgreSQL.

**Result:** The complete voting flow worked successfully.

## Day 5 — Documentation, Git and Teardown

### Documentation

- Finalized `README.md` with project architecture, infrastructure, deployment and access instructions.
- Finalized `notes.md` with the work completed across all five days.
- Prepared the final project presentation and live-demo material.

### Git submission

- Reviewed the repository changes.
- Ensured private keys, database passwords, environment files and Terraform state were excluded from Git.
- Committed the completed project changes.
- Pushed the project to the remote Git repository.

### AWS teardown

- Ran `terraform destroy`.
- Successfully destroyed **22 AWS resources**.
- Ran `verify-teardown.sh` to check that the project's billable resources were removed.

Verification result:

```text
TEARDOWN VERIFIED (11/11)
```

All 11 teardown checks passed, including checks for remaining tagged Voting App resources, keys and secrets.

**Result:** The AWS infrastructure was successfully destroyed and the teardown verification passed.

## Future Improvements

- Use a dedicated PostgreSQL application user instead of the default `postgres` superuser.
- Review the npm dependency audit warnings.
- Consider additional monitoring and centralized logging.
- Consider deploying across multiple Availability Zones for higher availability.

## Final Project Status

**Project 1 completed.**

- Infrastructure provisioned with Terraform.
- Three-server application deployed successfully.
- Vote-to-Worker-to-Database flow tested successfully.
- Deployment automated with `deploy.sh`.
- Documentation completed.
- Git changes committed and pushed.
- AWS resources destroyed.
- Teardown verification passed: **11/11 checks**.