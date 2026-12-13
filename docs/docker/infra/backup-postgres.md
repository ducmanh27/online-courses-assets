# Hướng dẫn backup và restore PostgreSQL

Tài liệu này dành cho PostgreSQL trong Infra Server, chạy bằng Docker Compose. Thực hiện trên **Infra Server** (nơi có container `online-courses-db`), không phải App Server `/opt/app`.

Quy trình dùng `pg_dump` định dạng custom để có thể kiểm tra và khôi phục bằng `pg_restore`; đồng thời lưu cấu hình roles/global của PostgreSQL. Backup cục bộ không thay thế cho bản sao off-site.

## 1. Kiểm tra trước khi backup

Đăng nhập Infra Server và xác nhận Compose cùng database đang hoạt động:

```bash
cd /opt/infra
sudo docker compose --env-file .env.infra -f docker-compose.infra.yml ps
sudo docker exec online-courses-db pg_isready -U postgres -d ocdb
```

Lệnh thứ hai phải báo server đang nhận kết nối. Nếu tên database hoặc user của bạn khác `ocdb`/`postgres`, dùng giá trị tương ứng trong `/opt/infra/.env.infra`. Không đưa mật khẩu database vào command line.

## 2. Cài và chạy script backup

Script đi kèm repository là `docs/docker/infra/backup-db.sh`. Từ thư mục gốc repository trên server, cài script với quyền root:

```bash
sudo install -o root -g root -m 700 \
  docs/docker/infra/backup-db.sh /opt/infra/backup-db.sh
```

Script đọc `/opt/infra/.env.infra`, gọi `pg_dump -Fc` bên trong container, kiểm tra archive bằng `pg_restore --list`, lưu thêm `pg_dumpall --globals-only`, tạo checksum và chỉ giữ 14 ngày backup cục bộ. Nó đặt quyền thư mục backup là `700`; dump và file globals chứa dữ liệu nhạy cảm.

Chạy thử thủ công trước khi tạo lịch:

```bash
sudo /opt/infra/backup-db.sh
sudo ls -lh /var/backups/online-courses/postgres
```

Mỗi lần chạy thành công phải tạo ba file: `ocdb_<timestamp>.dump`, `ocdb_<timestamp>.dump.sha256` và `globals_<timestamp>.sql`. Tên database trong file dump thay đổi theo `POSTGRES_DB`.

Kiểm tra checksum và khả năng đọc archive, thay `<dump-file>` bằng tên file thật:

```bash
sudo sh -c 'cd /var/backups/online-courses/postgres && sha256sum -c <dump-file>.sha256'
sudo sh -c 'docker exec -i online-courses-db pg_restore --list \
  < /var/backups/online-courses/postgres/<dump-file>'
```

Không xem việc tạo file là đủ: cần định kỳ khôi phục thử theo mục 4.

## 3. Tự động hóa bằng cron

Chuẩn bị log chỉ đọc được bởi root, rồi mở crontab của root:

```bash
sudo touch /var/log/online-courses-db-backup.log
sudo chown root:root /var/log/online-courses-db-backup.log
sudo chmod 600 /var/log/online-courses-db-backup.log
sudo crontab -e
```

Thêm lịch chạy mỗi ngày lúc 02:00 theo múi giờ của server:

```cron
0 2 * * * /opt/infra/backup-db.sh >> /var/log/online-courses-db-backup.log 2>&1
```

Kiểm tra cron và log:

```bash
sudo systemctl status cron
sudo crontab -l
sudo tail -n 50 /var/log/online-courses-db-backup.log
timedatectl
```

Log cần được rotate; có thể tạo `/etc/logrotate.d/online-courses-db-backup`:

```text
/var/log/online-courses-db-backup.log {
    weekly
    rotate 8
    compress
    missingok
    notifempty
    create 0600 root root
}
```

Cron chỉ ghi log, không đảm bảo có người nhận được cảnh báo khi job thất bại. Cấu hình hệ thống monitoring để cảnh báo khi backup không xuất hiện đúng hạn hoặc log có lỗi. Chạy backup hằng ngày cũng có nghĩa là có thể mất gần 24 giờ dữ liệu; nếu yêu cầu thấp hơn, cần tăng tần suất hoặc cấu hình PostgreSQL WAL archiving/PITR.

## 4. Thử restore an toàn

Thử trên staging hoặc tạo database thử nghiệm trên Infra Server; **không restore thử vào database production**. Đảm bảo còn đủ dung lượng đĩa. Thay `<dump-file>` bằng file đã kiểm tra ở mục 2:

```bash
sudo docker exec online-courses-db createdb -U postgres ocdb_restore_test

sudo sh -c 'docker exec -i online-courses-db pg_restore \
  -U postgres -d ocdb_restore_test --no-owner --no-acl --exit-on-error \
  < /var/backups/online-courses/postgres/<dump-file>'

sudo docker exec online-courses-db psql \
  -U postgres -d ocdb_restore_test -c '\dt'
```

Kiểm tra các bảng và dữ liệu quan trọng; nếu có thể, chạy smoke test ứng dụng với database thử nghiệm. Khi đã xác nhận xong, chỉ xóa đúng database thử nghiệm:

```bash
sudo docker exec online-courses-db dropdb -U postgres ocdb_restore_test
```

`globals_<timestamp>.sql` lưu định nghĩa roles và quyền toàn cluster. File có thể chứa password hash; bảo vệ như backup database. Khi phục hồi sang cluster mới, kiểm tra roles cần thiết trước khi áp dụng file này: không chạy nguyên trạng vào cluster đang hoạt động vì roles có thể đã tồn tại.

## 5. Restore vào database production

Đây là thao tác gây gián đoạn và có thể thay thế dữ liệu trong database đích. Trước khi bắt đầu:

1. Xác nhận đúng Infra Server, đúng tên database đích và đúng file backup; chạy kiểm tra checksum.
2. Tạm dừng API để tránh ghi dữ liệu trong lúc restore.
3. Giữ lại bản backup hiện tại và thông báo cửa sổ bảo trì.
4. Đảm bảo roles/owner cần thiết đã tồn tại; script backup riêng globals nhưng không tự restore roles.

Khôi phục dump custom vào database đích:

```bash
sudo sh -c 'docker exec -i online-courses-db pg_restore \
  -U postgres -d ocdb --clean --if-exists --single-transaction --exit-on-error \
  < /var/backups/online-courses/postgres/<dump-file>'
```

`--clean` xóa các object hiện có trong **database đích** trước khi tạo lại. Kiểm tra kỹ `-d ocdb` trước khi chạy; không bỏ `--clean` nếu mục tiêu là thay thế toàn bộ nội dung bằng backup vì object cũ có thể còn sót. Sau restore, xác minh bảng/dữ liệu và log ứng dụng, rồi mới khởi động lại API.

Nếu database đích chưa có, tạo đúng tên database trước khi restore. Nếu cần phục hồi cả cluster sau sự cố, phục hồi roles/global trước theo quy trình đã kiểm tra trên staging, sau đó mới restore database.

## 6. Bản sao off-site và bảo mật

- `/var/backups` nằm trên cùng server với database, nên không bảo vệ khi mất server, ổ đĩa hoặc tài khoản quản trị. Sao chép backup tới máy/kho khác.
- Dùng truyền tải và lưu trữ mã hóa, hạn chế quyền truy cập, bật versioning hoặc immutable retention nếu kho hỗ trợ. Đặt retention off-site riêng, ví dụ 30 ngày trở lên theo yêu cầu khôi phục.
- Tránh dùng `rclone sync` nếu chưa chủ ý về hành vi xóa ở đích; cân nhắc `copy` hoặc công cụ backup có mã hóa và retention.
- Lưu `.env.infra`/secrets riêng trong kho mã hóa; không để plaintext cạnh dump, không commit lên Git.
- Thử khôi phục từ **bản off-site** định kỳ. Backup chỉ đáng tin khi restore thành công và thời gian khôi phục đáp ứng yêu cầu.

## 7. Khắc phục nhanh

| Triệu chứng | Kiểm tra |
| --- | --- |
| `No such container` | Đang ở đúng Infra Server chưa? Kiểm tra `docker compose ... ps` và tên container. |
| `pg_dump` lỗi | Kiểm tra trạng thái container, tên DB/user trong `.env.infra`, rồi xem `docker logs online-courses-db`. |
| Archive rỗng hoặc lỗi `pg_restore --list` | Không dùng file đó để restore; xem log backup và chạy lại sau khi sửa nguyên nhân. |
| Cron không tạo file | Kiểm tra `sudo crontab -l`, `systemctl status cron`, quyền script và `/var/log/online-courses-db-backup.log`. |
| Hết dung lượng | Kiểm tra `df -h`; không xóa backup duy nhất còn dùng được. Chuyển bản cũ sang off-site trước khi dọn. |

