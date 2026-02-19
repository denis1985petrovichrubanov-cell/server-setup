#!/bin/bash
set -e  # Выход при любой ошибке

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Функция для вывода разделителя
separator() {
    echo -e "${BLUE}==================================================${NC}"
}

# Функция для генерации случайного свободного порта
generate_port() {
    while true; do
        PORT=$((RANDOM % 60000 + 5000))
        # Проверяем, что порт не занят и не совпадает с базовыми
        if ! ss -tuln | grep -q ":$PORT " && [ "$PORT" -ne 443 ] && [ "$PORT" -ne 80 ] && [ "$PORT" -ne 22 ]; then
            echo $PORT
            return
        fi
    done
}

# Проверка аргументов
DOMAIN=$1
BASE_PORT=$2

separator
echo -e "${GREEN}УСТАНОВКА WORDPRESS + 5x REALITY VPN${NC}"
separator

if [ -z "$DOMAIN" ] || [ -z "$BASE_PORT" ]; then
    echo -e "${RED}Usage: bash install.sh your-domain.com base_port${NC}"
    echo -e "Example: bash install.sh my-cool-site.com 10000"
    exit 1
fi

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Run as root${NC}"
    exit 1
fi

# Проверка, что домен указывает на этот сервер
echo -e "${YELLOW}Проверка домена...${NC}"
SERVER_IP=$(curl -s -4 ifconfig.me)
DOMAIN_IP=$(dig +short $DOMAIN | head -1)

if [ -z "$DOMAIN_IP" ]; then
    echo -e "${RED}Ошибка: Не удалось получить IP домена $DOMAIN${NC}"
    echo "Убедитесь, что домен существует и имеет A-запись"
    exit 1
fi

if [ "$SERVER_IP" != "$DOMAIN_IP" ]; then
    echo -e "${RED}Ошибка: Домен $DOMAIN ($DOMAIN_IP) не указывает на этот сервер ($SERVER_IP)${NC}"
    echo "Добавьте A-запись для домена и запустите скрипт снова"
    exit 1
fi
echo -e "${GREEN}✓ Домен $DOMAIN -> $SERVER_IP OK${NC}"
separator

# Генерация портов для 5 inbounds
echo -e "${YELLOW}Генерация портов для 5 inbounds...${NC}"
declare -a VPN_PORTS
for i in {1..5}; do
    PORT=$(generate_port)
    VPN_PORTS+=($PORT)
    echo -e "  Канал $i: порт ${YELLOW}$PORT${NC}"
done
separator

# Начало установки
echo -e "${GREEN}1. Обновление системы${NC}"
separator
apt update -y
apt upgrade -y

separator
echo -e "${GREEN}2. Установка базовых пакетов${NC}"
separator
apt install -y curl wget socat git unzip ufw openssl \
nginx mariadb-server php-fpm php-mysql php-cli php-curl php-gd \
php-mbstring php-xml php-xmlrpc php-soap php-intl php-zip \
certbot python3-certbot-nginx iptables-persistent net-tools dnsutils \
ufw

separator
echo -e "${GREEN}3. Включение BBR${NC}"
separator
grep -q "tcp_congestion_control=bbr" /etc/sysctl.conf || {
    echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
}
sysctl -p

separator
echo -e "${GREEN}4. Настройка файрвола (UFW)${NC}"
separator
# Сброс правил UFW
ufw --force reset

# Базовые правила
ufw default deny incoming
ufw default allow outgoing

# Разрешаем SSH (с лимитом)
ufw limit 22/tcp comment 'SSH'

# Разрешаем HTTP/HTTPS для WordPress
ufw allow 80/tcp comment 'HTTP'
ufw allow 443/tcp comment 'HTTPS'

# Разрешаем порты для VPN
for port in "${VPN_PORTS[@]}"; do
    ufw allow "$port/tcp" comment "VPN inbound $port"
done

ufw --force enable
echo -e "${GREEN}✓ Файрвол настроен${NC}"
separator

separator
echo -e "${GREEN}5. Настройка NGINX для WordPress${NC}"
separator

mkdir -p /var/www/$DOMAIN
chown -R www-data:www-data /var/www/$DOMAIN

cat > /etc/nginx/sites-available/$DOMAIN <<EOF
server {
    listen 80;
    server_name $DOMAIN;
    root /var/www/$DOMAIN;
    index index.php index.html;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/var/run/php/php8.1-fpm.sock;
    }

    location ~ /\.ht {
        deny all;
    }
}
EOF

ln -sf /etc/nginx/sites-available/$DOMAIN /etc/nginx/sites-enabled/
nginx -t
systemctl restart nginx
echo -e "${GREEN}✓ NGINX настроен${NC}"
separator

separator
echo -e "${GREEN}6. Установка WordPress${NC}"
separator

cd /tmp
wget -q https://wordpress.org/latest.tar.gz
tar -xzf latest.tar.gz
cp -r wordpress/* /var/www/$DOMAIN/
chown -R www-data:www-data /var/www/$DOMAIN
rm -rf wordpress latest.tar.gz
echo -e "${GREEN}✓ WordPress загружен${NC}"
separator

separator
echo -e "${GREEN}7. Создание базы данных WordPress${NC}"
separator
DB_NAME="wp_$(openssl rand -hex 4)"
DB_USER="user_$(openssl rand -hex 4)"
DB_PASS=$(openssl rand -base64 24)

mysql -e "CREATE DATABASE $DB_NAME CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
mysql -e "CREATE USER '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';"
mysql -e "GRANT ALL PRIVILEGES ON $DB_NAME.* TO '$DB_USER'@'localhost';"
mysql -e "FLUSH PRIVILEGES;"

cp /var/www/$DOMAIN/wp-config-sample.php /var/www/$DOMAIN/wp-config.php

# Генерация солей WordPress
SALT=$(curl -s https://api.wordpress.org/secret-key/1.1/salt/)
SALT_ESCAPED=$(echo "$SALT" | sed 's/[\/&]/\\&/g')

# Замена стандартных настроек
sed -i "s/database_name_here/$DB_NAME/" /var/www/$DOMAIN/wp-config.php
sed -i "s/username_here/$DB_USER/" /var/www/$DOMAIN/wp-config.php
sed -i "s/password_here/$DB_PASS/" /var/www/$DOMAIN/wp-config.php

# Удаляем старые соли
sed -i '/AUTH_KEY/d' /var/www/$DOMAIN/wp-config.php
sed -i '/SECURE_AUTH_KEY/d' /var/www/$DOMAIN/wp-config.php
sed -i '/LOGGED_IN_KEY/d' /var/www/$DOMAIN/wp-config.php
sed -i '/NONCE_KEY/d' /var/www/$DOMAIN/wp-config.php
sed -i '/AUTH_SALT/d' /var/www/$DOMAIN/wp-config.php
sed -i '/SECURE_AUTH_SALT/d' /var/www/$DOMAIN/wp-config.php
sed -i '/LOGGED_IN_SALT/d' /var/www/$DOMAIN/wp-config.php
sed -i '/NONCE_SALT/d' /var/www/$DOMAIN/wp-config.php

# Вставляем соли
sed -i "/\/* That's all, stop editing!/i $SALT_ESCAPED" /var/www/$DOMAIN/wp-config.php

echo -e "${GREEN}✓ База данных WordPress создана${NC}"
echo "  База: $DB_NAME"
echo "  Пользователь: $DB_USER"
echo "  Пароль: $DB_PASS"
separator

separator
echo -e "${GREEN}8. Получение SSL сертификата${NC}"
separator
certbot --nginx -d $DOMAIN --non-interactive --agree-tos -m admin@$DOMAIN --redirect
echo -e "${GREEN}✓ SSL сертификат получен${NC}"
separator

separator
echo -e "${GREEN}9. Установка 3x-ui${NC}"
separator
bash <(curl -Ls https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh)

systemctl stop x-ui
separator

separator
echo -e "${GREEN}10. Генерация ключей для 5 inbounds${NC}"
separator

# Определение пути к Xray
XRAY_BIN="/usr/local/x-ui/bin/xray-linux-amd64"
if [ ! -f "$XRAY_BIN" ]; then
    XRAY_BIN="xray"
fi

# Генерация ключей Reality
KEYS=$($XRAY_BIN x25519)
PRIVATE_KEY=$(echo "$KEYS" | grep Private | awk '{print $3}')
PUBLIC_KEY=$(echo "$KEYS" | grep Public | awk '{print $3}')

# Генерация UUID и shortId для 5 пользователей
declare -a UUIDS
declare -a SHORT_IDS
for i in {1..5}; do
    UUIDS+=($(uuidgen))
    SHORT_IDS+=($(openssl rand -hex 8))
done

mkdir -p /var/log/xray

CONFIG="/usr/local/x-ui/bin/config.json"

# Создание конфигурации с 5 inbounds
cat > $CONFIG <<EOF
{
  "log": {
    "access": "/var/log/xray/access.log",
    "error": "/var/log/xray/error.log",
    "loglevel": "warning"
  },
  "inbounds": [
EOF

for i in {0..4}; do
    cat >> $CONFIG <<EOF
    {
      "listen": "0.0.0.0",
      "port": ${VPN_PORTS[$i]},
      "protocol": "vless",
      "settings": {
        "clients": [{
          "id": "${UUIDS[$i]}",
          "flow": "xtls-rprx-vision"
        }],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$DOMAIN:443",
          "xver": 0,
          "serverNames": ["$DOMAIN"],
          "privateKey": "$PRIVATE_KEY",
          "shortIds": ["${SHORT_IDS[$i]}"]
        }
      }
    }$(if [ $i -lt 4 ]; then echo ","; fi)
EOF
done

cat >> $CONFIG <<EOF
  ],
  "outbounds": [{
    "protocol": "freedom"
  }]
}
EOF

echo -e "${GREEN}✓ Конфигурация Xray создана${NC}"
separator

separator
echo -e "${GREEN}11. Настройка rate limit для портов VPN${NC}"
separator

# Добавляем rate limit для каждого порта VPN
for port in "${VPN_PORTS[@]}"; do
    iptables -A INPUT -p tcp --dport $port --syn -m limit --limit 1/s --limit-burst 3 -j ACCEPT
    iptables -A INPUT -p tcp --dport $port --syn -j DROP
done

# Сохраняем правила iptables
netfilter-persistent save
echo -e "${GREEN}✓ Rate limit настроен${NC}"
separator

separator
echo -e "${GREEN}12. Настройка systemd sandbox для x-ui${NC}"
separator

mkdir -p /etc/systemd/system/x-ui.service.d
cat > /etc/systemd/system/x-ui.service.d/override.conf <<EOF
[Service]
PrivateTmp=yes
ProtectSystem=strict
ReadWritePaths=/etc/x-ui /var/log/xray /usr/local/x-ui/bin
NoNewPrivileges=yes
PrivateDevices=yes
ProtectHome=yes
ProtectControlGroups=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectClock=yes
SystemCallArchitectures=native
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
RestrictNamespaces=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
EOF

systemctl daemon-reload
echo -e "${GREEN}✓ Systemd sandbox настроен${NC}"
separator

separator
echo -e "${GREEN}13. Настройка ротации логов${NC}"
separator

cat > /etc/logrotate.d/xray <<EOF
/var/log/xray/*.log {
    daily
    rotate 7
    compress
    missingok
    notifempty
    create 0640 root root
    sharedscripts
    postrotate
        systemctl restart x-ui > /dev/null
    endscript
}
EOF

systemctl restart x-ui
systemctl enable x-ui
echo -e "${GREEN}✓ Ротация логов настроена${NC}"
separator

separator
echo -e "${GREEN}14. Настройка SSH по ключу${NC}"
separator

# Создаём директорию .ssh если её нет
mkdir -p /root/.ssh
chmod 700 /root/.ssh

# Проверяем наличие SSH-ключей
if [ ! -f /root/.ssh/authorized_keys ] || [ ! -s /root/.ssh/authorized_keys ]; then
    echo -e "${RED}╔════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${RED}║                     ВНИМАНИЕ!                              ║${NC}"
    echo -e "${RED}╚════════════════════════════════════════════════════════════╝${NC}"
    echo -e "${YELLOW}SSH-ключи не найдены в /root/.ssh/authorized_keys${NC}"
    echo ""
    echo -e "${YELLOW}Вы подключились по паролю. Если сейчас отключить пароли,${NC}"
    echo -e "${YELLOW}вы НАВСЕГДА потеряете доступ к серверу!${NC}"
    echo ""
    echo -e "${GREEN}Варианты действий:${NC}"
    echo ""
    echo "1) Создать новый SSH-ключ автоматически (рекомендуется)"
    echo "2) Пропустить и настроить позже (НЕБЕЗОПАСНО)"
    echo "3) Прервать установку и настроить ключи вручную"
    echo ""
    echo -e "${YELLOW}Выберите вариант (1/2/3):${NC}"
    read -p "➜ " ssh_choice
    
    case $ssh_choice in
        1)
            echo -e "${GREEN}Создаём новый SSH-ключ...${NC}"
            ssh-keygen -t ed25519 -f /root/.ssh/id_ed25519 -N "" -q
            cat /root/.ssh/id_ed25519.pub >> /root/.ssh/authorized_keys
            chmod 600 /root/.ssh/authorized_keys
            echo -e "${GREEN}✅ Ключ создан!${NC}"
            echo ""
            echo -e "${YELLOW}⚠️  ВАЖНО: Сохраните приватный ключ!${NC}"
            echo ""
            echo "На локальной машине выполните одну из команд:"
            echo ""
            echo "🔑 Linux/Mac:"
            echo "mkdir -p ~/.ssh && scp root@$SERVER_IP:/root/.ssh/id_ed25519 ~/.ssh/ && chmod 600 ~/.ssh/id_ed25519"
            echo ""
            echo "🔑 Windows (PowerShell):"
            echo "scp root@$SERVER_IP:/root/.ssh/id_ed25519 C:\Users\%USERNAME%\.ssh\"
            echo ""
            echo -e "${YELLOW}После сохранения ключа нажмите Enter для продолжения...${NC}"
            read
            
            # Проверяем, сохранил ли пользователь ключ
            echo -e "${YELLOW}Ключ сохранён? (y/n):${NC}"
            read -p "➜ " saved
            if [ "$saved" != "y" ]; then
                echo -e "${RED}Пожалуйста, сохраните ключ перед продолжением!${NC}"
                echo -e "${YELLOW}Нажмите Enter когда ключ будет сохранён...${NC}"
                read
            fi
            SKIP_SSH=0
            ;;
        2)
            echo -e "${YELLOW}⚠️  Пропускаем настройку SSH. Парольный вход остаётся включённым.${NC}"
            echo -e "${YELLOW}   Это НЕБЕЗОПАСНО! Настройте ключи позже вручную.${NC}"
            SKIP_SSH=1
            ;;
        3)
            echo -e "${RED}Установка прервана пользователем.${NC}"
            echo "Настройте SSH-ключи вручную и запустите скрипт снова."
            exit 1
            ;;
        *)
            echo -e "${RED}Неверный выбор. Установка прервана.${NC}"
            exit 1
            ;;
    esac
else
    echo -e "${GREEN}✅ SSH-ключи найдены в /root/.ssh/authorized_keys${NC}"
    SKIP_SSH=0
fi

# Применяем настройки SSH
if [ "$SKIP_SSH" = "0" ]; then
    echo -e "${YELLOW}Настраиваем SSH на вход только по ключам...${NC}"
    
    # Резервное копирование
    cp /etc/ssh/sshd_config /etc/ssh/sshd_config.backup.$(date +%Y%m%d_%H%M%S)
    
    # Отключаем пароли, включаем ключи
    sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
    sed -i 's/^#*PubkeyAuthentication.*/PubkeyAuthentication yes/' /etc/ssh/sshd_config
    sed -i 's/^#*ChallengeResponseAuthentication.*/ChallengeResponseAuthentication no/' /etc/ssh/sshd_config
    sed -i 's/^#*PermitRootLogin.*/PermitRootLogin prohibit-password/' /etc/ssh/sshd_config
    
    # Добавляем, если строк вообще нет
    grep -q "^PasswordAuthentication" /etc/ssh/sshd_config || echo "PasswordAuthentication no" >> /etc/ssh/sshd_config
    grep -q "^PubkeyAuthentication" /etc/ssh/sshd_config || echo "PubkeyAuthentication yes" >> /etc/ssh/sshd_config
    grep -q "^ChallengeResponseAuthentication" /etc/ssh/sshd_config || echo "ChallengeResponseAuthentication no" >> /etc/ssh/sshd_config
    
    # Проверяем конфиг
    echo -e "${YELLOW}Проверка конфигурации SSH...${NC}"
    if sshd -t 2>/dev/null; then
        systemctl restart sshd
        echo -e "${GREEN}✅ SSH успешно настроен: вход только по ключам${NC}"
        
        # Тестовая проверка
        echo ""
        echo -e "${YELLOW}⚠️  ФИНАЛЬНАЯ ПРОВЕРКА:${NC}"
        echo -e "${YELLOW}Откройте НОВЫЙ терминал и проверьте подключение:${NC}"
        echo "   ssh root@$SERVER_IP"
        echo ""
        echo -e "${YELLOW}Если подключение работает - нажмите Enter${NC}"
        echo -e "${YELLOW}Если нет - у вас есть 60 секунд для отмены (Ctrl+C)${NC}"
        echo ""
        
        for i in {60..1}; do
            echo -ne "\r${YELLOW}Ожидание $i секунд... ${NC}"
            sleep 1
        done
        echo ""
    else
        echo -e "${RED}❌ Ошибка в конфигурации SSH! Восстанавливаем...${NC}"
        cp /etc/ssh/sshd_config.backup.* /etc/ssh/sshd_config
        systemctl restart sshd
        echo -e "${YELLOW}SSH восстановлен. Настройте ключи вручную позже.${NC}"
    fi
else
    echo -e "${RED}╔════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${RED}║                    ВНИМАНИЕ!                               ║${NC}"
    echo -e "${RED}║  Парольный доступ по SSH остался ВКЛЮЧЁН!                  ║${NC}"
    echo -e "${RED}╚════════════════════════════════════════════════════════════╝${NC}"
    echo ""
    echo -e "${YELLOW}Инструкция по ручной настройке:${NC}"
    echo "1. На локальной машине создайте ключи: ssh-keygen -t ed25519"
    echo "2. Скопируйте ключ: ssh-copy-id root@$SERVER_IP"
    echo "3. На сервере выполните:"
    echo "   sed -i 's/PasswordAuthentication yes/PasswordAuthentication no/' /etc/ssh/sshd_config"
    echo "   systemctl restart sshd"
fi
separator

separator
echo -e "${GREEN}15. Очистка истории и сохранение данных${NC}"
separator

# Очистка истории команд
history -c
unset HISTFILE

# Сохраняем результаты в защищенный файл
cat > /root/vpn_credentials.txt <<EOF
========================================
🎯 WORDPRESS + 5x REALITY VPN УСТАНОВЛЕНО
========================================
📅 Дата: $(date)
🌐 Сервер IP: $SERVER_IP
🌐 Домен: $DOMAIN
🔑 Публичный ключ Reality: $PUBLIC_KEY

📊 WORDPRESS:
   - Админка: https://$DOMAIN/wp-admin
   - База данных: $DB_NAME
   - Пользователь БД: $DB_USER
   - Пароль БД: $DB_PASS

📡 VPN КАНАЛЫ (VLESS+REALITY):

EOF

for i in {0..4}; do
    cat >> /root/vpn_credentials.txt <<EOF
✅ КАНАЛ $((i+1)):
   - Порт: ${VPN_PORTS[$i]}
   - UUID: ${UUIDS[$i]}
   - ShortID: ${SHORT_IDS[$i]}
   - serverName: $DOMAIN
   - flow: xtls-rprx-vision
   - Публичный ключ: $PUBLIC_KEY

   📎 Строка подключения:
   vless://${UUIDS[$i]}@$SERVER_IP:${VPN_PORTS[$i]}?encryption=none&security=reality&type=tcp&flow=xtls-rprx-vision&sni=$DOMAIN&pbk=$PUBLIC_KEY&fp=chrome&sid=${SHORT_IDS[$i]}#VPN%20$DOMAIN%20$((i+1))

EOF
done

cat >> /root/vpn_credentials.txt <<EOF
========================================
🔐 SSH ДОСТУП:
   - Сервер: $SERVER_IP
   - Порт: 22
   - Пользователь: root
   - Метод: $(if [ "$SKIP_SSH" = "0" ]; then echo "ТОЛЬКО КЛЮЧИ"; else echo "ПАРОЛЬ (НЕБЕЗОПАСНО!)"; fi)

$(if [ "$SKIP_SSH" = "0" ] && [ -f /root/.ssh/id_ed25519 ]; then
    echo "   Приватный ключ сохранён на сервере: /root/.ssh/id_ed25519"
    echo "   Скачайте его на свой компьютер!"
fi)

========================================
⚠️  ВАЖНЫЕ ЗАМЕЧАНИЯ:
1. Сохраните этот файл в безопасном месте!
2. Для подключения используйте любой клиент с поддержкой Reality
3. В клиенте обязательно установите uTLS fingerprint = chrome
4. Рекомендуется отключить sniffing в клиенте
5. Все порты VPN имеют rate limit 1 SYN/сек
6. Xray работает в systemd sandbox с ограниченными правами
========================================
EOF

chmod 600 /root/vpn_credentials.txt

separator
echo -e "${GREEN}УСТАНОВКА ЗАВЕРШЕНА!${NC}"
separator
echo -e "${YELLOW}Все данные сохранены в: /root/vpn_credentials.txt${NC}"
echo -e "${YELLOW}Файл защищён (chmod 600) - только root может читать${NC}"
echo ""
echo -e "${GREEN}Краткая информация:${NC}"
echo "Домен: $DOMAIN"
echo "WordPress admin: https://$DOMAIN/wp-admin"
echo "Публичный ключ Reality: $PUBLIC_KEY"
echo ""
echo -e "${YELLOW}Порты VPN:${NC}"
for i in {0..4}; do
    echo "  Канал $((i+1)): порт ${VPN_PORTS[$i]}, UUID: ${UUIDS[$i]:0:8}..."
done
echo ""
if [ "$SKIP_SSH" = "0" ]; then
    echo -e "${GREEN}✅ SSH настроен безопасно (только ключи)${NC}"
else
    echo -e "${RED}⚠️  SSH остаётся с парольным доступом! Настройте ключи вручную.${NC}"
fi
separator
