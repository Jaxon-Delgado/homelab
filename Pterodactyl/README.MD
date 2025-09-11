# Pterradactyl Game Server Dashboard

## Overview

This project is an overview of installing and configuring Pterodacty as a game server dashboard that utilizes Wings that acts as the communication proxy between the game server and the panel.

---

## Objectives 

1. Install and configure Pterodactyl
2. Install and configure Wings
3. Install and configure a game server
4. Configure the game server to be managed by Wings
5. Configure the game server to be managed by Pterodactyl

---

## Hardware and Software Requirements

### Hardware

- Proxmox VE Host
- At least 1 CPU
- At least 2 GB of RAM
- At least 10 GB of storage

### Software

- Proxmox VE
- Ubuntu 20.04
- Docker
- Docker Compose
- Pterodactyl Panel
- Pterodactyl Wings

---

## Networking & Ports

- 8080/TCP - Pterodactyl Panel
- 8081/TCP - Pterodactyl Wings
- 80**/TCP - Other Pterodactyl Wings Ports

---

## Step 1: Install and Configure Pterodactyl

### Dependencies

- PHP `8.2` or `8.3` with the following extensions:
  - `cli`
  - `openssl`
  - `gd`
  - `mysql`
  - `PDO`
  - `mbstring`
  - `tokenizer`
  - `bcmath`
  - `xml` or `dom`
  - `curl`
  - `zip`
  - `fpm` (This is only required if you are using Nginx as your web server)
- MariaDB `10.6` or higher
- Redis `6.2` or higher
- Node.js `16.14` or higher
- A web server
- `curl`
- `tar`
- `unzip`
- `git`
- `composer`

### Installation

Information on how to install Pterodactyl can be found at the [Pterodactyl Docs](https://pterodactyl.io/panel/getting_started.html).

Pterodactyl is meant to run on your web server. You will need root access to your server to run the panel. 

```bash
# Add "add-apt-repository universe" command
apt -y install software-properties-common curl apt-transport-https ca-certificates gnupg

# Add aditional repositories for PHP 8.3
FC_ALL=C.UTF-8 add-apt-repository -y ppa:ondrej/php

# Add Redis official APT repository
curl -fsSL https://packages.redis.io/gpg | sudo gpg --dearmor -o /usr/share/keyrings/redis-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/redis-archive-keyring.gpg] https://packages.redis.io/deb $(lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/redis.list

# Update the package list
apt update

# Install PHP 8.3
apt -y install php8.3 php8.3-{common,cli,gd,mysql,mbstring,bcmath,xml,fpm,curl,zip} mariadb-server nginx tar unzip git redis-server
```
