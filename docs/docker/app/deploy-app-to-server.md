# Hướng dẫn deploy Online Courses lên server + Checklist

Tài liệu nội bộ · Stack: Nginx (reverse proxy) + online-courses-api (:8080) + online-courses-web (:3000) chạy bằng Docker Compose trên VPS Ubuntu

## 1. Tổng quan kiến trúc

```
Internet → Nginx (80/443, SSL) ─┬─ /api/*  → online-courses-api:8080
                                ├─ /ws/*   → online-courses-api:8080 (WebSocket)
                                └─ /*      → online-courses-web:3000
```

- Chỉ **Nginx** mở port ra ngoài (80, 443). API và Web chỉ `expose` trong Docker network.
- Nginx resolve service theo **tên** qua DNS nội bộ Docker (`resolver 127.0.0.11`), nên **không cần cấu hình IP container**.
- IP chỉ dùng ở một chỗ duy nhất: **A record DNS** trỏ domain về IP của VPS.

## 2. Chuẩn bị trước khi deploy

### 2.1 Domain

- Mua domain ở nhà đăng ký bất kỳ (Namecheap, Cloudflare, PA Vietnam...). Ví dụ dùng trong tài liệu: `courses.example.com`.
- Sau khi có IP VPS, tạo **A record**: `courses.example.com` → `<IP VPS>`.
- DNS có thể mất vài phút đến vài giờ để cập nhật. Kiểm tra bằng `dig +short courses.example.com`.

### 2.2 VPS

- Hệ điều hành: Ubuntu 22.04 hoặc 24.04 LTS.
- Cấu hình đề xuất: **2 vCPU, 4GB RAM, 40GB SSD** trở lên (Spring Boot + Next.js + DB chạy 2GB sẽ rất sát).
- Vị trí: Việt Nam hoặc Singapore để độ trễ thấp cho người dùng Việt Nam.
- Nên bật backup/snapshot của nhà cung cấp VPS.

### 2.3 Thông tin cần có sẵn

- Image (hoặc source) của API và Web, biến môi trường production cho từng service.
- Thông tin database (loại DB, mật khẩu mạnh).
- Email dùng để đăng ký Let's Encrypt.

## 3. Thiết lập server (làm một lần)

### 3.1 Bảo mật cơ bản

```bash
# Đăng nhập lần đầu bằng root, rồi tạo user riêng
adduser deploy
usermod -aG sudo deploy

# Copy SSH key cho user deploy, sau đó chỉnh /etc/ssh/sshd_config:
#   PermitRootLogin no
#   PasswordAuthentication no
systemctl restart ssh

apt update && apt upgrade -y
```

> Lưu ý: kiểm tra đăng nhập được bằng user `deploy` + SSH key ở một cửa sổ khác **trước khi** đóng phiên root, tránh tự khóa mình.

### 3.2 Firewall

```bash
ufw allow OpenSSH
ufw allow 80
ufw allow 443
ufw enable
ufw status
```

### 3.3 Cài Docker

```bash
curl -fsSL https://get.docker.com | sh
usermod -aG docker deploy
# đăng xuất rồi đăng nhập lại để nhận quyền group docker
docker compose version
```

### 3.4 Cấu trúc thư mục đề xuất

```
/opt/app/
├── docker-compose.yml
├── .env                  # biến môi trường (KHÔNG commit lên git)
└── nginx/
    ├── default.conf
    └── proxy.conf
```

## 4. Lấy chứng chỉ SSL (Let's Encrypt)

Làm **trước khi** chạy nginx (nginx cần cert mới khởi động được). Điều kiện: DNS đã trỏ đúng và port 80 đang trống.

```bash
sudo docker run --rm -p 80:80 -v /etc/letsencrypt:/etc/letsencrypt \
  certbot/certbot certonly --standalone -d courses.example.com \
  -m you@example.com --agree-tos -n
```

Cert nằm ở `/etc/letsencrypt/live/courses.example.com/`.

### Gia hạn tự động

Cert hết hạn sau 90 ngày. Thêm vào `sudo crontab -e`:

```bash
0 3 * * 1 docker run --rm -p 80:80 -v /etc/letsencrypt:/etc/letsencrypt certbot/certbot renew --standalone --pre-hook "docker compose -f /opt/app/docker-compose.yml stop nginx" --post-hook "docker compose -f /opt/app/docker-compose.yml start nginx"
```

- Lệnh `renew` chỉ gia hạn khi cert còn dưới 30 ngày, nên chạy hằng tuần là an toàn.
- Cách này dừng nginx vài giây mỗi lần gia hạn thật. Nếu không chấp nhận downtime, cân nhắc Caddy (tự lo cert) hoặc dùng webroot challenge.
- Kiểm tra thử: `certbot renew --dry-run`.

## 5. File cấu hình

### 5.1 `docker-compose.yml`

```yaml
services:
  nginx:
    image: nginx:1.27-alpine
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./nginx/default.conf:/etc/nginx/conf.d/default.conf:ro
      - ./nginx/proxy.conf:/etc/nginx/snippets/proxy.conf:ro
      - /etc/letsencrypt:/etc/letsencrypt:ro
    depends_on: [online-courses-api, online-courses-web]

  online-courses-api:
    # image: ...
    restart: unless-stopped
    env_file: .env
    expose: ["8080"]      # KHÔNG dùng "ports"

  online-courses-web:
    # image: ...
    restart: unless-stopped
    expose: ["3000"]      # KHÔNG dùng "ports"
```

Nếu có database trong compose: không publish port DB ra ngoài, dùng volume để lưu dữ liệu, mật khẩu lấy từ `.env`.

### 5.2 `nginx/proxy.conf` (header dùng chung)

```nginx
proxy_http_version 1.1;

proxy_set_header Host              $http_host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-For   $remote_addr;
proxy_set_header X-Forwarded-Host  $http_host;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header Upgrade           $http_upgrade;
proxy_set_header Connection        $connection_upgrade;
```

### 5.3 `nginx/default.conf`

```nginx
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

# HTTP: chỉ redirect sang HTTPS
server {
    listen 80 default_server;
    server_name _;

    location / {
        return 301 https://$host$request_uri;
    }
}

server {
    listen 443 ssl default_server;
    http2 on;                              # nginx >= 1.25.1
    server_name courses.example.com;       # đổi thành domain thật

    resolver 127.0.0.11 valid=30s ipv6=off;

    ssl_certificate     /etc/letsencrypt/live/courses.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/courses.example.com/privkey.pem;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 10m;

    server_tokens off;
    client_max_body_size 100m;

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;

    gzip on;
    gzip_types text/plain text/css application/json application/javascript
               text/xml application/xml image/svg+xml;

    location ^~ /api/ {
        set $api_upstream online-courses-api:8080;
        proxy_pass http://$api_upstream$request_uri;
        include /etc/nginx/snippets/proxy.conf;

        proxy_set_header Forwarded "";
        proxy_set_header X-Forwarded-Port "";
        proxy_set_header X-Forwarded-Prefix "";
        proxy_set_header X-Forwarded-Ssl "";

        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
        proxy_buffering off;   # bỏ dòng này nếu API chỉ là REST thường
    }

    location ^~ /ws/ {
        set $api_upstream online-courses-api:8080;
        proxy_pass http://$api_upstream$request_uri;
        include /etc/nginx/snippets/proxy.conf;

        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;
    }

    location / {
        set $web_upstream online-courses-web:3000;
        proxy_pass http://$web_upstream$request_uri;
        include /etc/nginx/snippets/proxy.conf;

        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
}
```

### 5.4 Giải thích các thay đổi so với bản dev

- Cert `localhost.*` đổi sang cert Let's Encrypt; `server_name` là domain thật.
- Cả 3 location dùng chung một bộ header. Vì Nginx là lớp ngoài cùng nên dùng `$remote_addr` và `$scheme`, client không thể giả IP hay giao thức.
- Bỏ map `$forwarded_proto` (không còn cần).
- Thêm HSTS, http2, gzip, `server_tokens off`.
- Nếu sau này đặt Cloudflare/Load Balancer phía trước Nginx: phải đổi sang `$proxy_add_x_forwarded_for` kèm `set_real_ip_from` + `real_ip_header`, và cách xử lý cert cũng khác.

## 6. Triển khai

```bash
cd /opt/app

# 1. Kiểm tra cú pháp nginx trước khi chạy
docker run --rm \
  -v $PWD/nginx/default.conf:/etc/nginx/conf.d/default.conf:ro \
  -v $PWD/nginx/proxy.conf:/etc/nginx/snippets/proxy.conf:ro \
  -v /etc/letsencrypt:/etc/letsencrypt:ro \
  nginx:1.27-alpine nginx -t
# (lỗi "host not found in upstream" ở bước này là bình thường vì chưa có network; vì ta dùng biến nên thực tế không bị)

# 2. Khởi chạy
docker compose pull
docker compose up -d

# 3. Kiểm tra
docker compose ps
docker compose logs -f --tail=100
```

### Kiểm tra sau deploy

```bash
curl -I http://courses.example.com          # mong đợi 301 → https
curl -I https://courses.example.com         # mong đợi 200
curl -I https://courses.example.com/api/... # endpoint health của API
```

SSL: kiểm tra tại ssllabs.com/ssltest (mục tiêu A hoặc A+).

## 7. Cập nhật ứng dụng cho production

- Đổi mọi URL `localhost` sang `https://courses.example.com`: CORS allowed origins, base URL, callback OAuth/thanh toán, biến `NEXT_PUBLIC_*` (biến này được nhúng lúc build, cần build lại image).
- Cookie đặt `Secure`, `HttpOnly`, `SameSite` phù hợp.
- Spring Boot: đặt `server.forward-headers-strategy=framework` để nhận đúng `X-Forwarded-*`.
- Tắt debug, swagger/actuator không cần thiết hoặc chặn truy cập từ ngoài.
- WebSocket: nên có ping/pong ở phía ứng dụng để phát hiện kết nối chết.
- Secrets (mật khẩu DB, JWT secret, API key) để trong `.env`, `chmod 600 .env`, không commit lên git.

## 8. Vận hành

### Cập nhật phiên bản mới

```bash
cd /opt/app
docker compose pull
docker compose up -d
docker image prune -f
```

### Xem log / khởi động lại

```bash
docker compose logs -f online-courses-api
docker compose restart online-courses-web
docker compose exec nginx nginx -s reload   # sau khi sửa config nginx
```

### Backup

- Snapshot VPS định kỳ (ở nhà cung cấp).
- Dump DB hằng ngày, giữ tối thiểu 7 ngày, copy ra nơi khác (S3, Google Drive...).
- Backup `.env`, thư mục `nginx/` và `/etc/letsencrypt`.
- **Thử restore ít nhất một lần** để chắc backup dùng được.

### Giám sát

- Uptime monitor miễn phí: UptimeRobot, Better Stack.
- Theo dõi dung lượng đĩa và RAM: `df -h`, `free -h`, `docker stats`.
- Cấu hình giới hạn log Docker để không đầy đĩa:

```json
// /etc/docker/daemon.json
{ "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }
```

## 9. Xử lý sự cố thường gặp

| Triệu chứng | Nguyên nhân thường gặp | Cách xử lý |
| --- | --- | --- |
| Nginx không khởi động, báo không đọc được cert | Chưa lấy cert hoặc sai đường dẫn/domain | Kiểm tra `/etc/letsencrypt/live/<domain>/`, sửa lại đường dẫn |
| 502 Bad Gateway | API/Web chưa chạy, hoặc khác Docker network, sai tên service/port | `docker compose ps`, xem log, kiểm tra tên service và port |
| Certbot lấy cert thất bại | DNS chưa trỏ đúng, port 80 bị chiếm/chặn | `dig` kiểm tra DNS, `ufw status`, dừng nginx rồi thử lại |
| WebSocket tự ngắt | Thiếu header Upgrade/Connection hoặc timeout | Kiểm tra `/ws/` đã include proxy.conf và timeout 3600s |
| Upload file lớn bị 413 | `client_max_body_size` quá nhỏ | Tăng giá trị rồi reload nginx |
| Redirect loop hoặc cookie không lưu | Ứng dụng không nhận đúng `X-Forwarded-Proto` | Bật forward-headers ở backend, kiểm tra cookie Secure |
| Hết đĩa | Log hoặc image Docker tích tụ | `docker system df`, `docker image prune`, giới hạn log |

## 10. Checklist

### 10.1 Trước khi deploy

- [ ] Đã mua domain
- [ ] Đã mua VPS (Ubuntu LTS, tối thiểu 2 vCPU / 4GB RAM)
- [ ] Đã tạo A record trỏ domain về IP VPS và kiểm tra bằng `dig`
- [ ] Đã có image/source của API và Web, build thành công
- [ ] Đã chuẩn bị file `.env` production (mật khẩu mạnh, secret mới, không dùng giá trị dev)
- [ ] Đã đổi mọi URL `localhost` trong ứng dụng sang domain thật

### 10.2 Thiết lập server

- [ ] Tạo user không phải root, đăng nhập bằng SSH key
- [ ] Tắt đăng nhập root và đăng nhập bằng mật khẩu
- [ ] Cập nhật hệ điều hành (`apt update && apt upgrade`)
- [ ] Bật firewall: chỉ mở 22, 80, 443
- [ ] Cài Docker và Docker Compose
- [ ] Cấu hình giới hạn log Docker
- [ ] Bật backup/snapshot VPS

### 10.3 SSL và Nginx

- [ ] Lấy cert Let's Encrypt thành công
- [ ] Cấu hình cron gia hạn và chạy thử `renew --dry-run`
- [ ] `server_name` và đường dẫn cert đã đổi sang domain thật
- [ ] Header `X-Forwarded-*` thống nhất ở cả 3 location
- [ ] Đã thêm HSTS, gzip, `server_tokens off`, http2
- [ ] `proxy_buffering off` ở `/api/` chỉ giữ nếu có streaming/SSE
- [ ] `client_max_body_size` phù hợp nhu cầu upload
- [ ] `nginx -t` không báo lỗi

### 10.4 Docker Compose

- [ ] Chỉ Nginx publish port (80, 443); API, Web, DB dùng `expose` hoặc không mở
- [ ] Tất cả service dùng `restart: unless-stopped`
- [ ] Nginx và các service nằm cùng Docker network, tên service khớp cấu hình
- [ ] DB có volume lưu dữ liệu, không mở port DB ra ngoài
- [ ] File `.env` quyền `600`, không có trong git

### 10.5 Kiểm tra sau deploy

- [ ] `http://domain` tự chuyển sang `https://domain`
- [ ] Trang web mở được, không báo lỗi chứng chỉ
- [ ] Gọi thử API qua `/api/` thành công
- [ ] WebSocket qua `/ws/` kết nối và giữ được ổn định
- [ ] Đăng nhập/đăng xuất, cookie hoạt động đúng
- [ ] Upload file lớn hoạt động
- [ ] Không truy cập trực tiếp được `IP:8080` và `IP:3000` từ bên ngoài
- [ ] SSL Labs đạt A trở lên
- [ ] Swagger/actuator/debug không lộ ra ngoài

### 10.6 Vận hành định kỳ

- [ ] Có uptime monitor và nhận cảnh báo
- [ ] Có lịch dump DB tự động và đã thử restore
- [ ] Theo dõi dung lượng đĩa, RAM hằng tuần
- [ ] Cập nhật OS và image Docker định kỳ
- [ ] Cert gia hạn thành công (kiểm tra ngày hết hạn mỗi tháng)

## 11. Ghi chú mở rộng

- **Có Cloudflare/Load Balancer phía trước:** cần đổi sang `$proxy_add_x_forwarded_for`, thêm `set_real_ip_from` và `real_ip_header`, và xử lý cert theo chế độ SSL của Cloudflare.
- **Nhiều server / tải cao:** tách DB ra server riêng hoặc dùng DB managed, thêm upstream nhiều instance cho API.
- **CI/CD:** có thể tự động hóa bước `docker compose pull && up -d` bằng GitHub Actions qua SSH.

## 12. Đối chiếu với docker-compose prod thực tế

Mục này **ưu tiên hơn mục 5** khi hai bên khác nhau. Cấu trúc thực tế: `deploy/nginx/default.conf`, `deploy/certs/`; PostgreSQL và MinIO nằm ở **Infra Server** riêng, API kết nối qua `DB_HOST` và `MINIO_URL`.

### 12.1 Những điểm đã đúng

- Chỉ nginx publish port 80/443; API và Web không mở port ra ngoài.
- Cả 3 service cùng network `online-courses-app`, nginx gọi theo tên service nên không cần IP container.
- Có `SERVER_FORWARD_HEADERS_STRATEGY: framework`, healthcheck, `depends_on: service_healthy`, giới hạn RAM và `restart: unless-stopped`.
- `INTERNAL_API_URL` gọi API trong network nội bộ, SSR của Next.js không đi vòng qua internet.
- `/actuator` không bị lộ ra ngoài vì nginx chỉ chuyển tiếp `/api/`, `/ws/` và `/`.

### 12.2 Cần sửa hoặc kiểm tra

**1. Chứng chỉ SSL không khớp đường dẫn.** Compose đang mount `./deploy/certs` vào `/etc/nginx/certs`, trong khi mục 5 dùng `/etc/letsencrypt`. Cách đơn giản nhất là mount thẳng thư mục Let's Encrypt và mount thêm `proxy.conf` (nếu `default.conf` có `include`, thiếu file này nginx sẽ không khởi động):

```yaml
  nginx:
    image: nginx:1.27-alpine
    restart: unless-stopped
    depends_on:
      online-courses-web:
        condition: service_started
      online-courses-api:
        condition: service_healthy
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./deploy/nginx/default.conf:/etc/nginx/conf.d/default.conf:ro
      - ./deploy/nginx/proxy.conf:/etc/nginx/snippets/proxy.conf:ro
      - /etc/letsencrypt:/etc/letsencrypt:ro
    networks:
      - online-courses-app
```

Nếu muốn giữ `deploy/certs`, phải copy `fullchain.pem` và `privkey.pem` vào đó sau mỗi lần gia hạn (không dùng symlink, vì bind mount không đi theo symlink ra ngoài thư mục). Đảm bảo `deploy/certs` trên server **không còn** cert `localhost.*` của môi trường dev.

**2. Kết nối tới Infra Server: đây là chỗ cần cấu hình IP.**

- `DB_HOST` và `MINIO_URL` phải là IP/hostname của Infra Server. Nên dùng **IP private** (mạng nội bộ của nhà cung cấp VPS) hoặc VPN như WireGuard/Tailscale; đặt hai server cùng datacenter để giảm độ trễ.
- Firewall trên Infra Server chỉ cho phép IP của App Server vào port DB (5433) và port MinIO:

```bash
ufw allow from <IP_APP_SERVER> to any port 5433 proto tcp
ufw allow from <IP_APP_SERVER> to any port 9000 proto tcp
```

- **Cẩn thận với Docker:** port do Docker publish **bỏ qua luật UFW**. Nếu PostgreSQL/MinIO chạy bằng Docker trên Infra Server, hãy bind vào IP private (ví dụ `"10.0.0.5:5433:5432"`) thay vì `"5433:5432"`, hoặc dùng chain `DOCKER-USER`.
- PostgreSQL: giới hạn trong `pg_hba.conf` theo IP App Server với `scram-sha-256`, và nên bật SSL (`?sslmode=require` trong JDBC URL) nếu đi qua mạng không riêng tư.
- MinIO: không để `MINIO_URL` dạng `http://` đi qua internet công cộng. Nên dùng mạng private hoặc HTTPS. Ngoài ra, tạo **access key riêng chỉ có quyền trên bucket cần dùng** thay vì dùng tài khoản root (`MINIO_ROOT_USER`).

**3. Healthcheck dùng `curl`.** Nếu image API là JRE slim thì thường **không có curl**, healthcheck sẽ luôn thất bại, API bị `unhealthy`, và vì `depends_on: service_healthy` nên Web và nginx **không bao giờ khởi động**. Kiểm tra trước khi deploy:

```bash
docker run --rm --entrypoint sh online-courses-api:1.0.0 -c "which curl"
```

Nếu không có, cài curl trong Dockerfile hoặc đổi sang `wget`. Đồng thời xác nhận `management.endpoints.web.exposure.include` có `health`.

**4. Bộ nhớ của API.** Giới hạn container 700m khá sát cho Spring Boot. Nên đặt thêm để JVM tự tính theo giới hạn container, tránh bị OOM kill:

```yaml
    environment:
      JAVA_TOOL_OPTIONS: "-XX:MaxRAMPercentage=70"
```

Theo dõi bằng `docker stats` sau khi chạy thật. Tổng giới hạn hiện tại khoảng 1,2GB, VPS 2GB chạy được nhưng 4GB sẽ thoải mái hơn.

**5. Build trên server và biến `NEXT_PUBLIC_*`.**

- Các biến `NEXT_PUBLIC_*` được nhúng vào lúc **build**, nên đổi domain là phải build lại image Web.
- Khuyến nghị build ở máy local hoặc CI, push lên registry riêng (GHCR, Docker Hub private), server chỉ `docker compose pull`. Build trên VPS nhỏ dễ hết RAM.
- Dùng tag phiên bản (ví dụ `online-courses-web:1.0.0`) thay vì `latest` để rollback được.
- `APP_FRONTEND_URL` phải là `https://courses.example.com` (không có dấu `/` cuối) vì `NEXT_PUBLIC_API_URL` và `NEXT_PUBLIC_SITE_URL` lấy từ đây. `APP_CORS_ALLOWED_ORIGINS` cũng đặt đúng origin này.
- `NEXT_PUBLIC_WS_URL` đang để trống mặc định. Nếu frontend dùng WebSocket thì đặt `wss://courses.example.com/ws` (xác nhận lại với code frontend).

**6. Giới hạn log Docker.** Compose chưa có giới hạn log, thêm cho từng service:

```yaml
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
```

**7. Cấu hình Mail.** Compose chưa đặt `SPRING_MAIL_PORT`. Nhiều nhà cung cấp VPS **chặn port 25**, nên dùng SMTP port 587 (STARTTLS) hoặc 465 (SSL) và kiểm tra gửi mail thử sau deploy.

**8. Cron gia hạn cert.** Lệnh ở mục 4 phải dùng đúng tên file compose thực tế (ví dụ `docker-compose.prod.yml`) trong `--pre-hook` và `--post-hook`.

**9. Hành vi khi API lỗi.** Vì nginx `depends_on` API ở trạng thái healthy, nếu API không lên được thì nginx cũng không chạy, người dùng thấy site không truy cập được thay vì trang lỗi 502. Chấp nhận được, chỉ cần biết để xử lý sự cố.

### 12.3 Danh sách biến trong `.env` cần có

```properties
ONLINE_COURSES_API_IMAGE=registry.example.com/online-courses-api:1.0.0
ONLINE_COURSES_WEB_IMAGE=registry.example.com/online-courses-web:1.0.0

DB_HOST=<IP private Infra Server>
DB_PORT=5433
POSTGRES_DB=...
POSTGRES_USER=...
POSTGRES_PASSWORD=...

MINIO_URL=http://<IP private Infra Server>:9000
MINIO_ROOT_USER=<access key riêng>
MINIO_ROOT_PASSWORD=<secret key>

APP_FRONTEND_URL=https://courses.example.com
APP_CORS_ALLOWED_ORIGINS=https://courses.example.com
APP_JWT_SECRET=<openssl rand -base64 48>
APP_JWT_EXPIRATION=...

MAIL_HOST=...
MAIL_USERNAME=...
MAIL_PASSWORD=...

BACKEND_MEMORY_LIMIT=700m
FRONTEND_MEMORY_LIMIT=512m
```

`chmod 600 .env` và không commit lên git.

### 12.4 Checklist bổ sung

- [ ] Đường dẫn cert trong `default.conf` khớp với volume đã mount
- [ ] `proxy.conf` đã được mount (nếu dùng `include`)
- [ ] Image API có `curl` (hoặc đã đổi healthcheck) và `/actuator/health` trả 200
- [ ] API App Server kết nối được DB và MinIO bằng IP private
- [ ] Infra Server chỉ cho IP App Server vào port DB/MinIO; port Docker publish không bỏ qua firewall
- [ ] Đã bật SSL cho PostgreSQL hoặc đi qua mạng private/VPN
- [ ] MinIO dùng access key riêng, không dùng root
- [ ] Image Web được build với đúng `NEXT_PUBLIC_*` của domain production
- [ ] Image dùng tag phiên bản, đã push lên registry
- [ ] Đã thêm giới hạn log và `JAVA_TOOL_OPTIONS` cho API
- [ ] Gửi mail thử thành công (đúng port SMTP)
- [ ] Lệnh cron gia hạn cert dùng đúng tên file compose
