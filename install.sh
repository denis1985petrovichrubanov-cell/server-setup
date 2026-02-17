#!/bin/bash

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Функция для вывода цветного текста
print_message() {
    echo -e "${2}${1}${NC}"
}

# Проверка прав root
if [ "$EUID" -ne 0 ]; then
    print_message "❌ Запустите скрипт от root (sudo -i)" "$RED"
    exit 1
fi

# Функция для проверки успешности выполнения команды
check_success() {
    if [ $? -eq 0 ]; then
        print_message "✅ $1" "$GREEN"
    else
        print_message "❌ $1" "$RED"
        exit 1
    fi
}

# Приветствие
print_message "========================================" "$BLUE"
print_message "   УСТАНОВКА СЕРВЕРА ДЛЯ WORDPRESS + 3X-UI" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

# Ввод основных параметров
print_message "Введите домен (пример: nature-video.online):" "$YELLOW"
read DOMAIN

print_message "Введите email для SSL:" "$YELLOW"
read EMAIL

# Получение IP сервера
SERVER_IP=$(curl -s ifconfig.me)
print_message "IP сервера: $SERVER_IP" "$GREEN"

# Проверка DNS для домена
RESOLVED_IP=$(getent hosts $DOMAIN | awk '{ print $1 }')
if [ "$RESOLVED_IP" != "$SERVER_IP" ]; then
    print_message "⚠️  ВНИМАНИЕ: Домен не указывает на IP этого сервера!" "$YELLOW"
    print_message "IP сервера: $SERVER_IP" "$YELLOW"
    print_message "DNS домена: $RESOLVED_IP" "$YELLOW"
    print_message "" "$NC"
    print_message "Продолжить установку? (y/n):" "$YELLOW"
    read CONTINUE
    if [ "$CONTINUE" != "y" ]; then
        exit 1
    fi
fi

# Параметры установки
PANEL_PATH="panel"
PANEL_PORT="2053"
WP_DB="wp_db"
WP_USER="wp_user"
WP_ADMIN="admin"

# Генерация паролей
DB_PASS=$(openssl rand -base64 16 | tr -dc 'a-zA-Z0-9' | head -c 16)
WP_PASS=$(openssl rand -base64 16 | tr -dc 'a-zA-Z0-9' | head -c 16)
PANEL_USER="paneladmin"
PANEL_PASS=$(openssl rand -base64 16 | tr -dc 'a-zA-Z0-9' | head -c 16)
MYSQL_ROOT_PASS=$(openssl rand -base64 16 | tr -dc 'a-zA-Z0-9' | head -c 16)

# Вывод сгенерированных данных
print_message "📋 Сгенерированы следующие пароли:" "$GREEN"
print_message "   MySQL Root: $MYSQL_ROOT_PASS" "$NC"
print_message "   WordPress Admin: $WP_PASS" "$NC"
print_message "   3x-UI Admin: $PANEL_PASS" "$NC"
echo ""

# Выбор метода SSL
print_message "========================================" "$BLUE"
print_message "   ВЫБОР МЕТОДА SSL СЕРТИФИКАТА" "$BLUE"
print_message "========================================" "$BLUE"
echo ""
print_message "1. Let's Encrypt для ДОМЕНА (действителен 90 дней, автообновление)" "$NC"
print_message "2. Let's Encrypt для IP АДРЕСА (действителен 6 дней, автообновление)" "$NC"
print_message "3. Свой SSL сертификат (указать пути к файлам)" "$NC"
print_message "4. Без SSL (только HTTP)" "$NC"
echo ""
print_message "Примечание: Опции 1 и 2 требуют открытого порта 80" "$YELLOW"
echo ""
print_message "Выберите опцию (по умолчанию 1 для домена):" "$YELLOW"
read SSL_CHOICE

# Установка значения по умолчанию
SSL_CHOICE=${SSL_CHOICE:-1}

# Если выбран свой сертификат
if [ "$SSL_CHOICE" = "3" ]; then
    print_message "Введите путь к SSL сертификату (fullchain.pem):" "$YELLOW"
    read SSL_CERT_PATH
    print_message "Введите путь к приватному ключу (privkey.pem):" "$YELLOW"
    read SSL_KEY_PATH
    
    if [ ! -f "$SSL_CERT_PATH" ] || [ ! -f "$SSL_KEY_PATH" ]; then
        print_message "❌ Файлы сертификатов не найдены!" "$RED"
        exit 1
    fi
fi

# Обновление системы и установка пакетов
print_message "========================================" "$BLUE"
print_message "   УСТАНОВКА НЕОБХОДИМЫХ ПАКЕТОВ" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

apt update && apt upgrade -y
check_success "Обновление пакетов"

# Определение версии PHP для Ubuntu 22.04
PHP_VERSION="8.1"

apt install -y nginx mariadb-server php$PHP_VERSION-fpm php$PHP_VERSION-mysql \
php$PHP_VERSION-curl php$PHP_VERSION-gd php$PHP_VERSION-mbstring php$PHP_VERSION-xml \
php$PHP_VERSION-zip php$PHP_VERSION-intl unzip curl wget certbot python3-certbot-nginx \
ufw openssl software-properties-common
check_success "Установка пакетов"

# Включение сервисов
systemctl enable nginx mariadb php$PHP_VERSION-fpm
check_success "Включение сервисов"

# Настройка базы данных
print_message "========================================" "$BLUE"
print_message "   НАСТРОЙКА БАЗЫ ДАННЫХ" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

# Запуск MariaDB
systemctl start mariadb

# Настройка безопасности MariaDB
mysql <<MYSQL
ALTER USER 'root'@'localhost' IDENTIFIED BY '${MYSQL_ROOT_PASS}';
DELETE FROM mysql.user WHERE User='';
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
FLUSH PRIVILEGES;
CREATE DATABASE ${WP_DB};
CREATE USER '${WP_USER}'@'localhost' IDENTIFIED BY '${DB_PASS}';
GRANT ALL PRIVILEGES ON ${WP_DB}.* TO '${WP_USER}'@'localhost';
FLUSH PRIVILEGES;
MYSQL
check_success "Настройка базы данных"

# Установка WordPress
print_message "========================================" "$BLUE"
print_message "   УСТАНОВКА WORDPRESS" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

cd /var/www/
wget -q https://wordpress.org/latest.zip
unzip -q latest.zip
mv wordpress ${DOMAIN}
chown -R www-data:www-data /var/www/${DOMAIN}
check_success "Загрузка WordPress"

# Настройка wp-config
cp /var/www/${DOMAIN}/wp-config-sample.php /var/www/${DOMAIN}/wp-config.php
sed -i "s/database_name_here/${WP_DB}/" /var/www/${DOMAIN}/wp-config.php
sed -i "s/username_here/${WP_USER}/" /var/www/${DOMAIN}/wp-config.php
sed -i "s/password_here/${DB_PASS}/" /var/www/${DOMAIN}/wp-config.php

# Генерация ключей безопасности для wp-config
SALT=$(curl -s https://api.wordpress.org/secret-key/1.1/salt/)
if [ ! -z "$SALT" ]; then
    sed -i "/AUTH_KEY/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/SECURE_AUTH_KEY/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/LOGGED_IN_KEY/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/NONCE_KEY/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/AUTH_SALT/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/SECURE_AUTH_SALT/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/LOGGED_IN_SALT/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/NONCE_SALT/d" /var/www/${DOMAIN}/wp-config.php
    sed -i "/#@-/a $SALT" /var/www/${DOMAIN}/wp-config.php
fi

# Установка WP-CLI
curl -s -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
chmod +x wp-cli.phar
mv wp-cli.phar /usr/local/bin/wp
check_success "Установка WP-CLI"

# Установка WordPress через WP-CLI
cd /var/www/${DOMAIN}

# Определение протокола для URL
if [ "$SSL_CHOICE" = "4" ]; then
    SITE_URL="http://${DOMAIN}"
else
    SITE_URL="https://${DOMAIN}"
fi

sudo -u www-data wp core install \
--url="$SITE_URL" \
--title="Nature Video" \
--admin_user="${WP_ADMIN}" \
--admin_password="${WP_PASS}" \
--admin_email="${EMAIL}"
check_success "Установка WordPress"

# Создание страницы "Сайт в разработке"
PAGE_ID=$(sudo -u www-data wp post create \
--post_type=page \
--post_title="Сайт временно недоступен" \
--post_content="<h1>Nature Video</h1><p>Сайт находится в разработке. Скоро здесь будет много интересного!</p>" \
--post_status=publish \
--porcelain)

sudo -u www-data wp option update show_on_front page
sudo -u www-data wp option update page_on_front $PAGE_ID
check_success "Настройка главной страницы"

# Настройка Nginx
print_message "========================================" "$BLUE"
print_message "   НАСТРОЙКА NGINX" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

# Создание конфигурации Nginx в зависимости от выбора SSL
if [ "$SSL_CHOICE" = "1" ] || [ "$SSL_CHOICE" = "2" ] || [ "$SSL_CHOICE" = "3" ]; then
    # Конфигурация с поддержкой SSL
    cat > /etc/nginx/sites-available/${DOMAIN} <<NGINX
server {
    listen 80;
    server_name ${DOMAIN} www.${DOMAIN};
    
    # Перенаправление на HTTPS
    location / {
        return 301 https://\$server_name\$request_uri;
    }
}

server {
    listen 443 ssl http2;
    server_name ${DOMAIN} www.${DOMAIN};

    root /var/www/${DOMAIN};
    index index.php index.html;

    # SSL настройки (будут заменены certbot или настроены вручную)
    ssl_certificate /etc/ssl/certs/${DOMAIN}.crt;
    ssl_certificate_key /etc/ssl/private/${DOMAIN}.key;

    # SSL параметры
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;

    # Логи
    access_log /var/log/nginx/${DOMAIN}_access.log;
    error_log /var/log/nginx/${DOMAIN}_error.log;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location /${PANEL_PATH}/ {
        proxy_pass http://127.0.0.1:${PANEL_PORT}/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/var/run/php/php${PHP_VERSION}-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
    }

    location ~ /\.ht {
        deny all;
    }

    # Кэширование статических файлов
    location ~* \.(jpg|jpeg|png|gif|ico|css|js|woff|woff2|ttf|svg|eot)$ {
        expires 30d;
        add_header Cache-Control "public, no-transform";
    }
}
NGINX
else
    # Конфигурация только HTTP
    cat > /etc/nginx/sites-available/${DOMAIN} <<NGINX
server {
    listen 80;
    server_name ${DOMAIN} www.${DOMAIN};

    root /var/www/${DOMAIN};
    index index.php index.html;

    access_log /var/log/nginx/${DOMAIN}_access.log;
    error_log /var/log/nginx/${DOMAIN}_error.log;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location /${PANEL_PATH}/ {
        proxy_pass http://127.0.0.1:${PANEL_PORT}/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/var/run/php/php${PHP_VERSION}-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
    }

    location ~ /\.ht {
        deny all;
    }

    location ~* \.(jpg|jpeg|png|gif|ico|css|js|woff|woff2|ttf|svg|eot)$ {
        expires 30d;
        add_header Cache-Control "public, no-transform";
    }
}
NGINX
fi

# Активация конфигурации
ln -sf /etc/nginx/sites-available/${DOMAIN} /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default

# Проверка конфигурации Nginx
nginx -t
check_success "Проверка конфигурации Nginx"

systemctl reload nginx
check_success "Перезагрузка Nginx"

# Настройка SSL в зависимости от выбора
print_message "========================================" "$BLUE"
print_message "   НАСТРОЙКА SSL" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

case $SSL_CHOICE in
    1)
        # Let's Encrypt для домена
        print_message "Получение SSL сертификата для домена $DOMAIN..." "$YELLOW"
        certbot --nginx -d ${DOMAIN} -d www.${DOMAIN} --non-interactive --agree-tos -m ${EMAIL}
        check_success "Получение SSL сертификата"
        ;;
    2)
        # Let's Encrypt для IP
        print_message "Получение SSL сертификата для IP адреса..." "$YELLOW"
        certbot --nginx -d ${SERVER_IP} --non-interactive --agree-tos -m ${EMAIL}
        check_success "Получение SSL сертификата"
        ;;
    3)
        # Свой сертификат
        print_message "Настройка своего SSL сертификата..." "$YELLOW"
        cp "$SSL_CERT_PATH" "/etc/ssl/certs/${DOMAIN}.crt"
        cp "$SSL_KEY_PATH" "/etc/ssl/private/${DOMAIN}.key"
        chmod 600 "/etc/ssl/private/${DOMAIN}.key"
        systemctl reload nginx
        check_success "Настройка своего SSL сертификата"
        ;;
    4)
        # Без SSL
        print_message "SSL не будет настроен (только HTTP)" "$YELLOW"
        ;;
esac

# Установка 3x-ui
print_message "========================================" "$BLUE"
print_message "   УСТАНОВКА 3X-UI" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

bash <(curl -Ls https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh)
check_success "Установка 3x-ui"

# Настройка 3x-ui
sleep 5 # Ожидание запуска 3x-ui
x-ui setting -username ${PANEL_USER} -password ${PANEL_PASS}
x-ui setting -port ${PANEL_PORT}
x-ui restart
check_success "Настройка 3x-ui"

# Настройка фаервола
print_message "========================================" "$BLUE"
print_message "   НАСТРОЙКА ФАЙЕРВОЛА" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp comment 'SSH'
ufw allow 80/tcp comment 'HTTP'
ufw allow 443/tcp comment 'HTTPS'
echo "y" | ufw enable
check_success "Настройка фаервола"

# Сохранение данных установки
print_message "========================================" "$BLUE"
print_message "   СОХРАНЕНИЕ ДАННЫХ УСТАНОВКИ" "$BLUE"
print_message "========================================" "$BLUE"
echo ""

# Определение протокола для URL в информации
if [ "$SSL_CHOICE" = "4" ]; then
    PROTOCOL="http"
else
    PROTOCOL="https"
fi

cat > /root/install-info.txt <<INFO
╔════════════════════════════════════════════════════════╗
║              ДАННЫЕ УСТАНОВКИ СЕРВЕРА                  ║
╠════════════════════════════════════════════════════════╣
║                                                         ║
║  🌐 WORDPRESS:                                          ║
║  Сайт: ${PROTOCOL}://${DOMAIN}                         ║
║  Админка: ${PROTOCOL}://${DOMAIN}/wp-admin              ║
║  Логин: ${WP_ADMIN}                                     ║
║  Пароль: ${WP_PASS}                                      ║
║                                                         ║
║  🗄️ БАЗА ДАННЫХ:                                        ║
║  База: ${WP_DB}                                          ║
║  Пользователь: ${WP_USER}                                ║
║  Пароль БД: ${DB_PASS}                                    ║
║  Root MySQL: ${MYSQL_ROOT_PASS}                          ║
║                                                         ║
║  🚀 3X-UI ПАНЕЛЬ:                                        ║
║  URL: ${PROTOCOL}://${DOMAIN}/${PANEL_PATH}/             ║
║  Логин: ${PANEL_USER}                                    ║
║  Пароль: ${PANEL_PASS}                                    ║
║                                                         ║
║  🔧 СИСТЕМНАЯ ИНФОРМАЦИЯ:                                ║
║  IP сервера: ${SERVER_IP}                                ║
║  Домен: ${DOMAIN}                                        ║
INFO

# Добавление информации о SSL в файл
if [ "$SSL_CHOICE" = "1" ]; then
    echo "║  SSL: Let's Encrypt (домен)" >> /root/install-info.txt
elif [ "$SSL_CHOICE" = "2" ]; then
    echo "║  SSL: Let's Encrypt (IP)" >> /root/install-info.txt
elif [ "$SSL_CHOICE" = "3" ]; then
    echo "║  SSL: Пользовательский сертификат" >> /root/install-info.txt
    echo "║  Путь к сертификату: $SSL_CERT_PATH" >> /root/install-info.txt
else
    echo "║  SSL: Не настроен (только HTTP)" >> /root/install-info.txt
fi

echo "║                                                         " >> /root/install-info.txt
echo "╚════════════════════════════════════════════════════════╝" >> /root/install-info.txt

chmod 600 /root/install-info.txt
check_success "Сохранение данных"

# Финальное сообщение
print_message "========================================" "$GREEN"
print_message "   ✅ УСТАНОВКА УСПЕШНО ЗАВЕРШЕНА!" "$GREEN"
print_message "========================================" "$GREEN"
echo ""
print_message "📁 Все данные сохранены в файле:" "$YELLOW"
print_message "   cat /root/install-info.txt" "$NC"
echo ""
print_message "🔑 Основные доступы:" "$YELLOW"
echo ""
if [ "$SSL_CHOICE" = "4" ]; then
    print_message "   WordPress: http://${DOMAIN}" "$NC"
else
    print_message "   WordPress: https://${DOMAIN}" "$NC"
fi
print_message "   WordPress admin: /wp-admin (логин: ${WP_ADMIN})" "$NC"
echo ""
if [ "$SSL_CHOICE" = "4" ]; then
    print_message "   3x-UI панель: http://${DOMAIN}/${PANEL_PATH}/" "$NC"
else
    print_message "   3x-UI панель: https://${DOMAIN}/${PANEL_PATH}/" "$NC"
fi
print_message "   3x-UI логин: ${PANEL_USER}" "$NC"
echo ""
print_message "⚠️  Сохраните эти данные в безопасном месте!" "$RED"
print_message "========================================" "$GREEN"