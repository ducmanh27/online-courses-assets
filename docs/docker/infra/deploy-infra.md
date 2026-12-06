# Hướng dẫn triển khai Infra Server (PostgreSQL + MinIO)

Tài liệu nội bộ · Infra Server chạy riêng, phục vụ App Server (Nginx + API + Web) · Đi kèm tài liệu "Hướng dẫn deploy Online Courses lên server + Checklist"

## 1. Tổng quan

```
App Server (Nginx + API + Web)
      │  mạng LAN / private / VPN
      ▼
Infra Server
 ├─ PostgreSQL     :5432  (bind theo DB_BIND)
 ├─ MinIO API      :9000  (bind theo MINIO_BIND)
 └─ MinIO Console  :9090  (chỉ 127.0.0.1, vào qua SSH tunnel)
```

Nguyên tắc:

- Ứng dụng **không** dùng tài khoản quản trị. API dùng **user DB riêng (`ocapp`)** và **access key MinIO riêng (`ocapp`)**. Tài khoản `postgres` và root MinIO chỉ dùng để quản trị/backup, không đưa vào `.env` của App Server.
- Chỉ App Server được nối vào DB và MinIO; không mở các port này ra internet.
- Ghim phiên bản image, không dùng `latest`.

## 2. Kết quả review

| Mức độ | Vấn đề | Xử lý |
| --- | --- | --- |
| Nghiêm trọng | Ứng dụng đang dùng superuser `postgres` và root MinIO | Tạo user/access key riêng (mục 6, 7) |
| Nghiêm trọng | `minio/minio:latest` chỉ còn trong cache. Theo nhiều nguồn cộng đồng, MinIO đã gỡ image community khỏi Docker Hub và repo GitHub đã archived từ 25/04/2026 | Đóng gói bằng `docker save`, ghim tag, `pull_policy: never` (mục 3) |
| Cao | `DB_BIND`/`MINIO_BIND` = `0.0.0.0` | Chấp nhận khi test trong LAN cô lập; production phải dùng IP private/VPN (mục 10) |
| Cao | Lệch port: Infra map `5432`, compose App Server mặc định `DB_PORT=5433` | Đặt `DB_PORT=5432` ở `.env` App Server |
| Cao | `MINIO_MEMORY_LIMIT=10g` lệch với mặc định `1g` | Đặt 1g–2g tùy RAM |
| Cao | Mật khẩu mặc định `postgres`, `minioadmin` | Sinh ngẫu nhiên: `openssl rand -hex 24` |
| Cao | Chưa có backup | Mục 9 |
| Trung bình | Tag chưa ghim, chưa giới hạn log, thiếu `name:`, `restart: always` | Đã sửa trong compose ở mục 4 |

## 3. Chuẩn bị image MinIO (save / load)

Vì image gốc không còn tải được từ Docker Hub, image trong cache của bạn có thể là bản duy nhất, nên cần đóng gói và chép sang máy deploy.

**Trên máy đang có image:**

```bash
# 1. Xem phiên bản và kiến trúc của image
docker run --rm --entrypoint minio minio/minio:latest --version
docker image inspect minio/minio:latest --format '{{.Architecture}} {{.Created}}'

# 2. Gắn tag cố định theo phiên bản vừa xem (thay phần RELEASE... cho đúng)
docker tag minio/minio:latest online-courses/minio:RELEASE.2025-XX-XXTXX-XX-XXZ

# 3. Xuất ra file và tạo checksum
docker save online-courses/minio:RELEASE.2025-XX-XXTXX-XX-XXZ | gzip > minio-image.tar.gz
sha256sum minio-image.tar.gz > minio-image.sha256

# 4. Chép sang máy deploy
scp minio-image.tar.gz minio-image.sha256 deploy@<IP_INFRA>:/opt/infra/
```

**Trên máy deploy:**

```bash
cd /opt/infra
sha256sum -c minio-image.sha256
gunzip -c minio-image.tar.gz | docker load
docker images | grep minio
```

Lưu ý:

- Kiến trúc (`amd64`/`arm64`) của image phải trùng máy deploy, nếu không sẽ lỗi `exec format error`.
- Đặt `MINIO_IMAGE` trong `.env.infra` đúng tên tag vừa load. Compose dùng `pull_policy: never` nên sẽ không tìm tải từ Docker Hub.
- **Giữ lại file `minio-image.tar.gz`** làm bản lưu dài hạn (nên đẩy thêm lên registry riêng).
- Bản community đã dừng cập nhật, nên MinIO chỉ nên nằm trong mạng riêng. Về lâu dài cân nhắc chuyển sang kho tương thích S3 còn được bảo trì; vì API dùng S3/MinIO client nên thường chỉ cần đổi endpoint và credential.
- Khi chạy `pull`, chỉ pull service DB: `dci pull online-courses-db`.

## 4. File cấu hình

### 4.1 `docker-compose.infra.yml`

```yaml
name: online-courses-infra

services:
  online-courses-db:
    image: ${POSTGRES_IMAGE:-postgres:17}
    container_name: online-courses-db
    ports:
      - "${DB_BIND:-127.0.0.1}:${DB_PORT:-5432}:5432"
    environment:
      POSTGRES_DB: ${POSTGRES_DB}
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
    volumes:
      - postgres-data:/var/lib/postgresql/data
    healthcheck:
      test:
        - CMD-SHELL
        - pg_isready -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 10s
    stop_grace_period: 30s
    deploy:
      resources:
        limits:
          memory: ${DB_MEMORY_LIMIT:-1g}
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
    restart: unless-stopped
    networks:
      - online-courses-infra

  online-courses-minio:
    image: ${MINIO_IMAGE:?Hãy đặt MINIO_IMAGE trong file env}
    pull_policy: never               # image nạp bằng docker load
    container_name: online-courses-minio
    ports:
      - "${MINIO_BIND:-127.0.0.1}:${MINIO_PORT:-9000}:9000"
      - "127.0.0.1:9090:9090"        # Console: chỉ truy cập qua SSH tunnel
    environment:
      MINIO_ROOT_USER: ${MINIO_ROOT_USER}
      MINIO_ROOT_PASSWORD: ${MINIO_ROOT_PASSWORD}
    command: server /data --console-address ":9090"
    volumes:
      - minio-data:/data
    healthcheck:
      test: ["CMD", "mc", "ready", "local"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 10s
    deploy:
      resources:
        limits:
          memory: ${MINIO_MEMORY_LIMIT:-1g}
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
    restart: unless-stopped
    networks:
      - online-courses-infra

networks:
  online-courses-infra:
    driver: bridge

volumes:
  postgres-data:
  minio-data:
```

> **Cẩn thận với `name:`.** Tên volume được ghép từ tên project. Nếu máy này đã chạy compose cũ (chưa có `name:`), thêm `name: online-courses-infra` sẽ tạo **volume mới trống** và bạn sẽ thấy như mất dữ liệu. Chạy `docker volume ls` trước; nếu cần giữ dữ liệu, đặt `name:` trùng với tiền tố của volume cũ (ví dụ volume `infra_postgres-data` thì `name: infra`).

> **`docker compose down -v` xóa toàn bộ volume.** Trên production chỉ dùng `down`, không kèm `-v`.

### 4.2 `env.example.infra`

```properties
# ==========================================
# POSTGRESQL (tài khoản quản trị, KHÔNG dùng cho ứng dụng)
# ==========================================
POSTGRES_IMAGE=postgres:17
POSTGRES_DB=ocdb
POSTGRES_USER=postgres
POSTGRES_PASSWORD=CHANGE_ME            # openssl rand -hex 24

# Test LAN: IP LAN của máy Infra (hoặc 0.0.0.0 nếu LAN cô lập)
# Production: IP private/VPN của Infra Server, không dùng 0.0.0.0
DB_BIND=127.0.0.1
DB_PORT=5432                           # phải khớp DB_PORT ở .env của App Server

# ==========================================
# MINIO (tài khoản root, KHÔNG dùng cho ứng dụng)
# ==========================================
MINIO_IMAGE=online-courses/minio:RELEASE.2025-XX-XXTXX-XX-XXZ   # tag đã docker load
MINIO_ROOT_USER=CHANGE_ME_admin        # không dùng minioadmin
MINIO_ROOT_PASSWORD=CHANGE_ME          # openssl rand -hex 24

MINIO_BIND=127.0.0.1
MINIO_PORT=9000

# ==========================================
# RESOURCE LIMITS
# ==========================================
DB_MEMORY_LIMIT=1g
MINIO_MEMORY_LIMIT=1g
```

- Dùng `openssl rand -hex` để sinh mật khẩu: chỉ gồm `0-9a-f`, tránh lỗi với ký tự `$`, `"`, `#` trong `.env` và JDBC URL.
- File thật đặt tên `.env.infra`, `chmod 600`, không commit lên git.

## 5. Triển khai

**Bước 1. Chuẩn bị server:** làm theo mục 3.1–3.3 của tài liệu deploy (user `deploy`, SSH key, firewall chỉ mở SSH, cài Docker). Hai máy phải thấy nhau qua LAN/private/VPN.

**Bước 2. Đặt file và sinh mật khẩu**

```bash
sudo mkdir -p /opt/infra && sudo chown deploy:deploy /opt/infra
cd /opt/infra
# đặt docker-compose.infra.yml, env.example.infra, minio-image.tar.gz vào đây
cp env.example.infra .env.infra && chmod 600 .env.infra
openssl rand -hex 24      # chạy 2 lần: mật khẩu postgres và root MinIO
nano .env.infra
```

**Bước 3. Nạp image MinIO** (mục 3), rồi khởi động:

```bash
alias dci='docker compose --env-file .env.infra -f docker-compose.infra.yml'
dci config                      # kiểm tra file hợp lệ, biến đã đủ
dci pull online-courses-db
dci up -d
dci ps                          # cả hai service phải healthy
dci logs --tail=50
```

**Bước 4. Kiểm tra port đang lắng nghe**

```bash
docker ps --format 'table {{.Names}}\t{{.Ports}}'
```

## 6. Tạo user DB riêng thay cho `postgres`

Mô hình quyền:

- `postgres`: superuser, chỉ để quản trị và backup.
- `ocapp`: **chủ sở hữu database `ocdb`**, không phải superuser, chạy được migration (Flyway/Liquibase/JPA) mà không cần quyền cao hơn. API chỉ dùng user này.

Vào psql bằng tài khoản quản trị:

```bash
docker exec -it online-courses-db psql -U postgres -d ocdb
```

### 6.1 Trường hợp A: database mới, chưa có bảng

```sql
CREATE ROLE ocapp WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;
\password ocapp
ALTER DATABASE ocdb OWNER TO ocapp;
REVOKE CONNECT ON DATABASE ocdb FROM PUBLIC;
GRANT CONNECT ON DATABASE ocdb TO ocapp;
```

`\password` hỏi mật khẩu tương tác nên mật khẩu không nằm trong lịch sử shell hay log. Dùng mật khẩu sinh bằng `openssl rand -hex 24`.

### 6.2 Trường hợp B: đã có dữ liệu do `postgres` tạo (đang test)

Làm các lệnh ở 6.1, sau đó chuyển chủ sở hữu các đối tượng trong schema `public` sang `ocapp`, nếu không API sẽ gặp lỗi `must be owner of table` khi migration:

```sql
\c ocdb
ALTER SCHEMA public OWNER TO ocapp;

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER TABLE public.%I OWNER TO ocapp', r.tablename);
  END LOOP;
  FOR r IN SELECT sequencename FROM pg_sequences WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER SEQUENCE public.%I OWNER TO ocapp', r.sequencename);
  END LOOP;
  FOR r IN SELECT viewname FROM pg_views WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER VIEW public.%I OWNER TO ocapp', r.viewname);
  END LOOP;
END $$;
```

Không dùng `REASSIGN OWNED BY postgres`: lệnh này sẽ báo lỗi vì `postgres` sở hữu cả đối tượng hệ thống. Nếu dữ liệu chỉ là dữ liệu thử, cách nhanh hơn là xóa và tạo lại database rồi làm theo 6.1.

Nếu có kiểu dữ liệu (type), hàm hoặc view vật hóa thuộc `postgres` thì chuyển thêm bằng `ALTER ... OWNER TO ocapp`. Nếu migration cần extension không thuộc nhóm "trusted" (cần superuser), hãy tạo trước bằng `postgres`: `CREATE EXTENSION IF NOT EXISTS <tên>;`.

### 6.3 Kiểm tra

```sql
\du
SELECT tablename, tableowner FROM pg_tables WHERE schemaname = 'public';
```

Từ App Server (kết quả `rolsuper` phải là `f`):

```bash
docker run --rm -it postgres:17 psql -h <IP_INFRA> -p 5432 -U ocapp -d ocdb -c "select current_user, rolsuper from pg_roles where rolname = current_user"
```

## 7. Tạo access key MinIO riêng thay cho root

MinIO không có "access key" tách rời user thông thường: cách đơn giản là tạo **user** (access key = tên user, secret key = mật khẩu) và gắn **policy** chỉ cho đúng các bucket của ứng dụng.

**Bước 1. Xem bucket đang dùng**

```bash
docker exec -it online-courses-minio sh
# trong container:
mc alias set local http://localhost:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD"
mc ls local
exit
```

Ghi lại tên các bucket mà API dùng (khớp với cấu hình của API). Nếu API tự tạo bucket khi khởi động thì hãy tạo sẵn bằng `mc mb local/<tên>`.

**Bước 2. Tạo file `policy.json`** trên host (ví dụ có 2 bucket `online-courses` và `online-courses-media`; sửa lại cho đúng):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:GetBucketLocation", "s3:ListBucket"],
      "Resource": [
        "arn:aws:s3:::online-courses",
        "arn:aws:s3:::online-courses-media"
      ]
    },
    {
      "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"],
      "Resource": [
        "arn:aws:s3:::online-courses/*",
        "arn:aws:s3:::online-courses-media/*"
      ]
    }
  ]
}
```

**Bước 3. Tạo policy, user và gắn quyền**

```bash
docker cp policy.json online-courses-minio:/tmp/policy.json
docker exec online-courses-minio mc admin policy create local oc-app-policy /tmp/policy.json
docker exec online-courses-minio mc admin user add local ocapp 'SECRET_KEY_APP'
docker exec online-courses-minio mc admin policy attach local oc-app-policy --user ocapp
```

`SECRET_KEY_APP` sinh bằng `openssl rand -hex 24` (tối thiểu 8 ký tự). Nếu lệnh `policy create`/`attach` báo lỗi do bản `mc` cũ, thử `mc admin policy add` và `mc admin policy set`, hoặc xem `mc admin policy --help`.

**Bước 4. Kiểm tra bằng chính tài khoản mới**

```bash
docker exec online-courses-minio mc alias set appcheck http://localhost:9000 ocapp 'SECRET_KEY_APP'
docker exec online-courses-minio mc ls appcheck/online-courses     # phải liệt kê được
docker exec online-courses-minio mc admin info appcheck             # phải bị từ chối (không có quyền admin)
```

**Bước 5. Đổi mật khẩu root** nếu trước đó dùng giá trị yếu: sửa `MINIO_ROOT_PASSWORD` trong `.env.infra` rồi `dci up -d --force-recreate online-courses-minio`. MinIO đọc root từ biến môi trường mỗi lần khởi động. (Với Postgres thì khác: đổi `POSTGRES_PASSWORD` trong env **không** đổi mật khẩu của DB đã khởi tạo; phải chạy `ALTER ROLE postgres PASSWORD '...'`.)

## 8. Cập nhật App Server

Trong `.env` của App Server, thay toàn bộ credential bằng tài khoản riêng:

```properties
DB_HOST=<IP_INFRA>              # IP kết nối, không phải 0.0.0.0
DB_PORT=5432
POSTGRES_DB=ocdb
POSTGRES_USER=ocapp
POSTGRES_PASSWORD=MAT_KHAU_APP

MINIO_URL=http://<IP_INFRA>:9000
MINIO_ROOT_USER=ocapp           # compose App Server gán biến này vào MINIO_ACCESSKEY
MINIO_ROOT_PASSWORD=SECRET_KEY_APP
```

- Tên biến `*_ROOT_*` ở App Server gây nhầm lẫn. Nên đổi trong compose App Server thành `MINIO_ACCESS_KEY` và `MINIO_SECRET_KEY` (và `DB_USER`, `DB_PASSWORD`) để tách bạch với tài khoản quản trị.
- Sau khi chuyển, **xóa** mọi credential của `postgres` và root MinIO khỏi máy App Server.
- Khởi động lại API: `docker compose up -d online-courses-api`, rồi theo dõi log. Lỗi `AccessDenied` ở phía MinIO nghĩa là policy còn thiếu quyền; xem chính xác lệnh bị từ chối bằng `docker exec online-courses-minio mc admin trace local`.
- Nếu trình duyệt tải file trực tiếp từ MinIO (presigned URL hoặc bucket public), MinIO phải truy cập được từ internet qua domain có HTTPS và host trong URL ký phải khớp; bucket public cần `mc anonymous set download local/<bucket>`. Nếu API stream file qua `/api/` thì không cần.

## 9. Backup và restore

Backup bằng tài khoản quản trị `postgres` (không dùng `ocapp`). `/opt/infra/backup.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
cd /opt/infra
set -a; source .env.infra; set +a

BACKUP_DIR=/var/backups/online-courses
STAMP=$(date +%F_%H%M)
mkdir -p "$BACKUP_DIR"

# 1) PostgreSQL
docker exec online-courses-db pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB" > "$BACKUP_DIR/db_$STAMP.dump"

# 2) MinIO: đồng bộ thư mục dữ liệu của volume
MINIO_DIR=$(docker volume inspect -f '{{ .Mountpoint }}' online-courses-infra_minio-data)
rsync -a --delete "$MINIO_DIR/" "$BACKUP_DIR/minio-data/"

# 3) Giữ 7 ngày dump DB
find "$BACKUP_DIR" -maxdepth 1 -name 'db_*.dump' -mtime +7 -delete

# 4) Đẩy sang máy/kho khác (chọn một)
# rsync -a "$BACKUP_DIR/" backup@backup-host:/backups/online-courses/
# rclone sync "$BACKUP_DIR" remote:online-courses-backup
```

```bash
chmod +x /opt/infra/backup.sh && sudo apt install -y rsync
sudo crontab -e
# 0 2 * * * /opt/infra/backup.sh >> /var/log/oc-backup.log 2>&1
```

- Tên volume `online-courses-infra_minio-data` đúng khi compose có `name: online-courses-infra`; kiểm tra bằng `docker volume ls`.
- Backup phải có ít nhất một bản ở **máy khác**, và nên thử restore định kỳ.
- Backup cả `.env.infra` và file `minio-image.tar.gz`.

**Restore DB:**

```bash
docker exec -i online-courses-db pg_restore -U postgres -d ocdb --clean --if-exists < /var/backups/online-courses/db_YYYY-MM-DD_HHMM.dump
```

**Restore MinIO:** `dci stop online-courses-minio`, chép dữ liệu về đường dẫn của volume, rồi `dci start online-courses-minio`.

## 10. Test trong LAN và production

|  | Test trong LAN | Production |
| --- | --- | --- |
| `DB_BIND`, `MINIO_BIND` | IP LAN của máy Infra (tốt hơn `0.0.0.0`), hoặc `0.0.0.0` nếu mạng cô lập | IP private/VPN của Infra Server, không dùng `0.0.0.0` |
| `DB_HOST`, `MINIO_URL` ở App Server | IP LAN của máy Infra | IP private/VPN của Infra Server |
| Firewall | Không bắt buộc | Chỉ mở SSH ra internet |

- `0.0.0.0` là địa chỉ để **lắng nghe**, không phải địa chỉ để **kết nối**. App Server phải trỏ tới IP thật của máy Infra.
- Trên máy có IP public, `0.0.0.0` đưa DB và MinIO ra internet; Docker publish port còn bỏ qua UFW, nên bind IP private mới là lớp bảo vệ chính.
- Phương án thay thế khi không có mạng private: chặn bằng chain `DOCKER-USER` theo IP App Server, và bật SSL cho PostgreSQL (`?sslmode=require`) cùng HTTPS/VPN cho MinIO. Kiểm tra lại từ máy ngoài bằng `nc -zv -w 5 <IP_PUBLIC> 5432`; kết quả phải là timeout.
- Console MinIO: `ssh -L 9090:127.0.0.1:9090 deploy@<IP_INFRA>` rồi mở `http://localhost:9090`.

## 11. Xử lý sự cố

| Triệu chứng | Nguyên nhân thường gặp | Cách xử lý |
| --- | --- | --- |
| `password authentication failed for user "ocapp"` | Chưa đặt mật khẩu bằng `\password`, hoặc `.env` App Server sai | Đặt lại mật khẩu và kiểm tra `.env` |
| `must be owner of table`, `permission denied for schema public` | Đối tượng vẫn thuộc `postgres` | Làm mục 6.2 |
| `permission denied to create extension` | Extension cần superuser | Tạo extension bằng `postgres` |
| MinIO `Access Denied` | Policy thiếu bucket/action | `mc admin trace local`, bổ sung policy |
| `The Access Key Id you provided does not exist` | Sai access key hoặc chưa tạo user | Kiểm tra bằng `mc admin user list local` |
| `pull access denied` hoặc `No such image` khi `up` | Chưa `docker load`, hoặc sai tag trong `MINIO_IMAGE` | `docker images`, sửa `MINIO_IMAGE` |
| `exec format error` | Image khác kiến trúc máy deploy | Dùng image đúng `amd64`/`arm64` |
| `connection refused` từ App Server | `*_BIND` vẫn là `127.0.0.1`, sai port, hoặc firewall | `docker ps` xem mapping, kiểm tra `DB_PORT` |
| Mất dữ liệu sau khi thêm `name:` | Compose tạo volume mới trống | Xem cảnh báo ở mục 4.1 |
| Service `unhealthy` | Image thiếu `mc` hoặc cấu hình sai | Xem `dci logs`, chạy thử `docker exec ... mc ready local` |

## 12. Checklist

**Trước khi triển khai**

- [ ] Đã `docker save` image MinIO, có file `.tar.gz` và checksum, kiến trúc khớp máy deploy
- [ ] Đã `docker load` và `MINIO_IMAGE` trùng tag
- [ ] Đã sinh mật khẩu ngẫu nhiên cho `postgres` và root MinIO
- [ ] Đã kiểm tra `docker volume ls` trước khi thêm `name:`
- [ ] `MINIO_MEMORY_LIMIT` và `DB_MEMORY_LIMIT` phù hợp RAM

**Cấu hình và khởi động**

- [ ] `.env.infra` quyền `600`, không commit lên git
- [ ] `DB_BIND`/`MINIO_BIND` đúng môi trường (LAN test hoặc IP private)
- [ ] `dci config` không lỗi, `dci ps` cả hai service `healthy`

**Phân quyền (thay superuser và root)**

- [ ] Đã tạo role `ocapp` (không superuser), đặt mật khẩu bằng `\password`
- [ ] `ocdb` và các bảng trong `public` thuộc `ocapp`
- [ ] Đã tạo policy chỉ cho đúng các bucket của ứng dụng
- [ ] Đã tạo user MinIO `ocapp`, gắn policy, kiểm tra bằng `mc ls` và `mc admin info`
- [ ] `.env` App Server dùng `ocapp`, không còn credential `postgres`/root MinIO

**Kiểm tra**

- [ ] `DB_PORT` ở App Server khớp (5432)
- [ ] API kết nối DB, chạy migration, upload và tải file thành công
- [ ] Không còn lỗi `AccessDenied` trong log API/MinIO
- [ ] Từ internet không kết nối được 5432, 9000, 9090 (production)

**Vận hành**

- [ ] Cron backup chạy, có bản ở máy khác, đã thử restore
- [ ] Giữ lại `minio-image.tar.gz` và `.env.infra` ở nơi an toàn
- [ ] Theo dõi dung lượng đĩa và đặt uptime check tới `/minio/health/live`
- [ ] Có kế hoạch cho việc MinIO community đã dừng cập nhật
