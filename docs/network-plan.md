# AWS Network Plan – Voting Application

## 1. Architecture Overview

The voting application runs inside one AWS VPC with three EC2 instances distributed across one public subnet and two private subnets.

The web server is publicly accessible. The worker and data servers have private IP addresses only and are accessed through the web server using SSH ProxyJump.

**AWS Region:** `us-east-1`

### Network Address Plan

| Component | CIDR / Address |
|---|---|
| VPC | `10.0.0.0/16` |
| Public subnet | `10.0.1.0/24` |
| Private app subnet | `10.0.11.0/24` |
| Private data subnet | `10.0.12.0/24` |
| Web server | Public IP + private IP |
| Worker server | Private IP only |
| Data server | Private IP only |

## 2. Network Architecture Diagram

```mermaid
flowchart TB
    Internet((Internet Users))

    subgraph VPC["AWS VPC - 10.0.0.0/16"]
        
        IGW["Internet Gateway"]

        subgraph PUBLIC["Public Subnet - 10.0.1.0/24"]
            WEB["web-server - EC2<br/>Suggested: t3.small<br/>Public IP + Private IP<br/><br/>vote - Python :80<br/>result - Node.js :8080<br/>SSH Jump Host :22"]
            NAT["NAT Gateway<br/>Outbound internet access"]
        end

        subgraph APP["Private App Subnet - 10.0.11.0/24"]
            WORKER["worker-server - EC2<br/>Suggested: t3.medium<br/>Private IP only<br/><br/>worker - .NET<br/>Redis :6379<br/>PostgreSQL :5432"]
        end

        subgraph DATA["Private Data Subnet - 10.0.12.0/24"]
            DB["data-server - EC2<br/>Suggested: t3.small<br/>Private IP only<br/><br/>Redis :6379<br/>PostgreSQL :5432"]
        end
    end

    Internet -->|"HTTP :80"| IGW
    Internet -->|"HTTP :8080"| IGW
    IGW --> WEB

    WEB -->|"Redis :6379"| DB
    WORKER -->|"Redis :6379"| DB
    WORKER -->|"PostgreSQL :5432"| DB
    WEB -->|"PostgreSQL :5432"| DB

    WEB -.->|"SSH :22"| WORKER
    WEB -.->|"SSH :22"| DB

    WORKER -->|"Outbound internet"| NAT
    DB -->|"Outbound internet"| NAT
    NAT --> IGW
```

## 3. Application Traffic Flow

A vote travels through the following components:

| Step | Source | Destination | Port | Purpose |
|---|---|---|---|---|
| 1 | Browser | web-server | 80 | Submit a vote to Python |
| 2 | vote | Redis | 6379 | Store the vote in the queue |
| 3 | worker | Redis | 6379 | Retrieve pending votes |
| 4 | worker | PostgreSQL | 5432 | Save processed votes |
| 5 | result | PostgreSQL | 5432 | Read voting totals every second |
| 6 | Browser | web-server | 8080 | Display voting results |

**Expected result:** A user submits a vote, the worker processes it, PostgreSQL stores it, and the result application displays the updated total.

## 4. Server Responsibilities

| EC2 Instance | Services | Network |
|---|---|---|
| web-server | vote (Python), result (Node.js) | Public subnet |
| worker-server | worker (.NET) | Private app subnet |
| data-server | Redis, PostgreSQL | Private data subnet |

The worker server receives no public traffic. It only communicates with Redis and PostgreSQL and can be accessed through the web server for administration.

## 5. Internet Connectivity and Routing

### Internet Gateway

The Internet Gateway is attached to the VPC.

It provides internet connectivity for the public subnet, allowing external users to access the voting application.

### NAT Gateway

The NAT Gateway is deployed in the public subnet.

It allows the worker and data servers to initiate outbound internet connections, for example, to download Linux packages and updates.

Private servers cannot receive direct inbound internet connections.

### Route Tables

| Route Table | Destination | Target |
|---|---|---|
| Public | `10.0.0.0/16` | Local |
| Public | `0.0.0.0/0` | Internet Gateway |
| Private App | `10.0.0.0/16` | Local |
| Private App | `0.0.0.0/0` | NAT Gateway |
| Private Data | `10.0.0.0/16` | Local |
| Private Data | `0.0.0.0/0` | NAT Gateway |

Each subnet is associated with its corresponding route table.

## 6. Security Group Plan

Each EC2 instance has its own security group.

| Security Group | Protocol | Port | Source |
|---|---|---|---|
| web-sg | TCP | 80 | `0.0.0.0/0` |
| web-sg | TCP | 8080 | `0.0.0.0/0` |
| web-sg | TCP | 22 | My public IP `/32` |
| worker-sg | TCP | 22 | web-sg |
| data-sg | TCP | 22 | web-sg |
| data-sg | TCP | 6379 | web-sg and worker-sg |
| data-sg | TCP | 5432 | web-sg and worker-sg |

### Security Principles

- Only the web server has a public IP address.
- SSH access to the web server is restricted to my public IP.
- Private servers are accessed through the web server using SSH ProxyJump.
- Worker and data servers do not accept direct internet connections.
- Redis and PostgreSQL accept connections only from approved security groups.
- Security group references are used instead of CIDR blocks for internal access.
- IMDSv2 is required on all EC2 instances.

## 7. SSH Access Architecture

The web server acts as a jump host (bastion host).

```text
My Computer
    |
    | SSH :22
    v
web-server (Public IP)
    |
    | SSH :22
    +--------------------> worker-server (Private IP)
    |
    +--------------------> data-server (Private IP)
```

SSH access to private servers uses `ProxyJump`.

The private key is stored locally and must never be committed to Git.

## 8. Infrastructure Security and Availability

- All three EC2 instances run inside the same VPC.
- Worker and data servers have no public IP addresses.
- Redis and PostgreSQL listen on their private network interface.
- Security groups restrict access between services.
- Linux services run under dedicated non-root users using systemd.
- IMDSv2 is enforced on all instances.
- NAT Gateway provides outbound internet access to private servers.
- Terraform manages the infrastructure and its dependencies.

## 9. Proposed EC2 Instance Sizes

| Server | Suggested Instance | Reason |
|---|---|---|
| web-server | t3.small | Runs two lightweight web applications |
| worker-server | t3.medium | More memory for .NET build and processing |
| data-server | t3.small | Runs Redis and PostgreSQL |

These are initial sizing recommendations and can be adjusted based on actual memory usage and application performance.

## 10. Terraform Implementation Scope

Terraform will manage:

1. VPC and subnet creation.
2. Internet Gateway and NAT Gateway.
3. Public and private route tables.
4. Three security groups and their rules.
5. Three EC2 instances.
6. SSH key pair.
7. IMDSv2 configuration.
8. Required outputs for public and private IP addresses.
9. Remote Terraform state in S3 with versioning and state locking.

**Final architecture goal:** A secure three-server voting application where only the web tier is exposed to the internet, while the worker and database tiers remain private.
