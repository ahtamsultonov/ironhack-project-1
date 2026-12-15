# The firewall: one security group per machine (web-server, worker-server, data-server).

# Web server security group
resource "aws_security_group" "web" {
  name        = "votingapp-web-sg"
  description = "Public access to voting and results applications"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "Vote application"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Result application"
    from_port   = 4000
    to_port     = 4000
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "SSH from my IP"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "votingapp-web-sg"
  }
}

# Worker server security group
resource "aws_security_group" "worker" {
  name        = "votingapp-worker-sg"
  description = "Private worker server access"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH from web server"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.web.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "votingapp-worker-sg"
  }
}

# Data server security group
resource "aws_security_group" "data" {
  name        = "votingapp-data-sg"
  description = "Private Redis and PostgreSQL access"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH from web server"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.web.id]
  }

  ingress {
    description     = "Redis from web and worker"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [
      aws_security_group.web.id,
      aws_security_group.worker.id
    ]
  }

  ingress {
    description     = "PostgreSQL from web and worker"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [
      aws_security_group.web.id,
      aws_security_group.worker.id
    ]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "votingapp-data-sg"
  }
}
