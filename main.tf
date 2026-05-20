# ============================================================
# KEY PAIR
# ============================================================
# Reads the public key you generated with:
#   ssh-keygen -t rsa -b 2048 -f ~/.ssh/app-servers-key -N ""
resource "aws_key_pair" "app_key" {
  key_name   = "app-servers-key"
  public_key = file(var.ssh_public_key_path)

  tags = { Name = "app-servers-key" }
}


# ============================================================
# VPC
# ============================================================
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = { Name = "main-vpc" }
}


# ============================================================
# INTERNET GATEWAY
# ============================================================
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "main-igw" }
}


# ============================================================
# SUBNETS
# ============================================================

# Public subnets — app EC2 instances + ALB
resource "aws_subnet" "public_1" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "ap-south-1a"
  map_public_ip_on_launch = true

  tags = { Name = "public-subnet-1" }
}

resource "aws_subnet" "public_2" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.2.0/24"
  availability_zone       = "ap-south-1b"
  map_public_ip_on_launch = true

  tags = { Name = "public-subnet-2" }
}

# Private subnets — RDS only (no public IP)
resource "aws_subnet" "private_1" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.3.0/24"
  availability_zone = "ap-south-1a"

  tags = { Name = "private-subnet-1" }
}

resource "aws_subnet" "private_2" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.4.0/24"
  availability_zone = "ap-south-1b"

  tags = { Name = "private-subnet-2" }
}


# ============================================================
# ROUTE TABLE  (public subnets → internet gateway)
# ============================================================
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = { Name = "public-rt" }
}

resource "aws_route_table_association" "public_1" {
  subnet_id      = aws_subnet.public_1.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "public_2" {
  subnet_id      = aws_subnet.public_2.id
  route_table_id = aws_route_table.public.id
}


# ============================================================
# SECURITY GROUPS
# ============================================================

# App EC2 — allow SSH (22) and HTTP (80)
resource "aws_security_group" "app_sg" {
  name        = "app-sg"
  description = "Security group for app EC2 instances"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "SSH from anywhere (restrict to your IP in production)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTP from ALB"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "app-sg" }
}

# RDS — allow MySQL (3306) only from app EC2 security group
resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "Security group for RDS MySQL"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "MySQL from app servers only"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.app_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "rds-sg" }
}

# CLB — allow HTTP (80) from internet
resource "aws_security_group" "clb_sg" {
  name        = "clb-sg"
  description = "Security group for Classic Load Balancer"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTP from internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "clb-sg" }
}


# ============================================================
# APP EC2 INSTANCES  (count-based — change var to scale)
# ============================================================
resource "aws_instance" "app" {
  count = var.app_instance_count

  ami           = "ami-0f58b397bc5c1f2e8" # Ubuntu 22.04 LTS -- ap-south-1
  instance_type = var.instance_type

  # Distribute instances evenly across both public subnets
  subnet_id = count.index % 2 == 0 ? aws_subnet.public_1.id : aws_subnet.public_2.id

  vpc_security_group_ids = [aws_security_group.app_sg.id]
  key_name               = aws_key_pair.app_key.key_name

  # Bootstrap script runs once on first boot as root.
  # Installs Apache + PHP so the server is ready before Ansible runs.
  # DEBIAN_FRONTEND=noninteractive prevents apt interactive prompts blocking the install.
  user_data = <<-USERDATA
    #!/bin/bash
    set -e
    export DEBIAN_FRONTEND=noninteractive

    # Wait for apt lock released by cloud-init
    while fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; do sleep 5; done

    apt-get update -y
    apt-get install -y apache2 php php-mysql php-cli mysql-client libapache2-mod-php

    systemctl enable apache2
    systemctl start apache2

    # Placeholder page so CLB health check passes immediately
    rm -f /var/www/html/index.html
    echo "<?php echo '<h1>Bootstrap OK</h1>'; ?>" > /var/www/html/index.php
  USERDATA

  root_block_device {
    volume_size           = 8
    volume_type           = "gp3"
    delete_on_termination = true
  }

  tags = {
    Name = "app-server-${count.index + 1}"
  }
}


# ============================================================
# RDS MYSQL
# ============================================================
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "rds-subnet-group"
  subnet_ids = [aws_subnet.private_1.id, aws_subnet.private_2.id]

  tags = { Name = "rds-subnet-group" }
}

resource "aws_db_instance" "mysql" {
  identifier        = "myapp-mysql"
  engine            = "mysql"
  engine_version    = "8.0"
  instance_class    = "db.t3.micro"
  allocated_storage = 20
  storage_type      = "gp2"

  db_name  = var.db_name
  username = var.db_username
  password = var.db_password

  db_subnet_group_name   = aws_db_subnet_group.rds_subnet_group.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]

  skip_final_snapshot = true
  publicly_accessible = false
  multi_az            = false

  tags = { Name = "myapp-mysql" }
}


# ============================================================
# CLASSIC LOAD BALANCER (ELB)
# ============================================================
resource "aws_elb" "app_clb" {
  name            = "app-clb"
  internal        = false
  security_groups = [aws_security_group.clb_sg.id]
  subnets         = [aws_subnet.public_1.id, aws_subnet.public_2.id]

  # Register all app EC2 instances
  instances = aws_instance.app[*].id

  # Forward HTTP 80 → HTTP 80 on instances
  listener {
    instance_port     = 80
    instance_protocol = "HTTP"
    lb_port           = 80
    lb_protocol       = "HTTP"
  }

  health_check {
    target              = "HTTP:80/"
    healthy_threshold   = 2
    unhealthy_threshold = 2
    interval            = 30
    timeout             = 5
  }

  cross_zone_load_balancing   = true
  idle_timeout                = 60
  connection_draining         = true
  connection_draining_timeout = 30

  tags = { Name = "app-clb" }
}


# ============================================================
# AUTO-GENERATE ANSIBLE INVENTORY
# Every `terraform apply` rewrites this file automatically.
# Add/remove servers → re-apply → inventory is instantly updated.
# ============================================================
resource "local_file" "ansible_inventory" {
  content = templatefile("${path.module}/inventory.tmpl", {
    app_ips          = aws_instance.app[*].public_ip
    private_key_path = var.ssh_private_key_path
  })
  filename        = "../ansible/inventory.ini"
  file_permission = "0644"

  # Wait until all instances exist before writing the file
  depends_on = [aws_instance.app]
}


# ============================================================
# OUTPUTS
# ============================================================
output "app_instance_public_ips" {
  description = "Public IPs of all app EC2 instances"
  value       = aws_instance.app[*].public_ip
}

output "rds_endpoint" {
  description = "RDS MySQL endpoint — paste this into site.yml"
  value       = aws_db_instance.mysql.endpoint
}

output "load_balancer_dns" {
  description = "Classic Load Balancer DNS — open this in your browser to test"
  value       = aws_elb.app_clb.dns_name
}

output "ansible_inventory_path" {
  description = "Path to the auto-generated Ansible inventory"
  value       = local_file.ansible_inventory.filename
}

