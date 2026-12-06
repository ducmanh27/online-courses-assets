# Tạo admin đầu tiên trên production

Thực hiện một lần sau khi schema production đã được migrate. Chạy từ thư mục có `.env` và `docker-compose-app.prod.yml`. Xác nhận `.env` trỏ đúng production database, chứa `APP_JWT_SECRET` hợp lệ (Base64, giải mã tối thiểu 32 bytes), và image có cấu hình profile `bootstrap-admin`.

1. Kiểm tra database chưa có admin:

   ```sql
   SELECT username, email, role FROM users WHERE role = 'ADMIN';
   ```

2. Trong Linux/macOS Bash, đặt thông tin tài khoản. Thay các giá trị ví dụ bằng thông tin admin dự định sử dụng:

   ```bash
   export SPRING_PROFILES_ACTIVE=bootstrap-admin
   export BOOTSTRAP_ADMIN_USERNAME="<username-6-to-30-characters>"
   export BOOTSTRAP_ADMIN_EMAIL="<admin-email>"
   export BOOTSTRAP_ADMIN_FULL_NAME="<admin-name>"

   read -rsp "Admin password (minimum 12 characters): " BOOTSTRAP_ADMIN_PASSWORD; echo
   export BOOTSTRAP_ADMIN_PASSWORD
   trap 'unset SPRING_PROFILES_ACTIVE BOOTSTRAP_ADMIN_USERNAME BOOTSTRAP_ADMIN_EMAIL BOOTSTRAP_ADMIN_FULL_NAME BOOTSTRAP_ADMIN_PASSWORD' EXIT
   ```

3. Chạy one-off container:

   ```bash
   docker compose --env-file .env -f docker-compose-app.prod.yml run --rm --no-deps \
     --name online-courses-admin-bootstrap \
     -e SPRING_PROFILES_ACTIVE -e BOOTSTRAP_ADMIN_USERNAME -e BOOTSTRAP_ADMIN_EMAIL \
     -e BOOTSTRAP_ADMIN_FULL_NAME -e BOOTSTRAP_ADMIN_PASSWORD online-courses-api
   ```

4. Xác nhận container kết thúc thành công và kiểm tra tài khoản:

   ```sql
   SELECT username, email, role FROM users WHERE username = '<username>';
   ```

Bootstrap mã hóa mật khẩu bằng BCrypt, tắt web server và Flyway, rồi thoát. Nếu đã có admin hoặc username/email bị trùng, nó sẽ dừng mà không tạo tài khoản. Sau khi hoàn tất, chạy backend bình thường **không bật** profile `bootstrap-admin`. Không commit `.env` hoặc mật khẩu; seed trong `db/dev-migration` chỉ dành cho dev.
