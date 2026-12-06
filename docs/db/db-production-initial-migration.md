# Runbook: Khởi Tạo & Migrate Database Lần Đầu Lên Production (Empty DB)

* **Dự án:** `online-courses-api`
* **Công cụ Migration:** Flyway Maven Plugin (`9.22.3`)
* **Hệ quản trị CSDL:** PostgreSQL (`17.x`)
* **Mục tiêu:** Áp dụng toàn bộ chuỗi migration khởi tạo lên database production trống (`<< Empty Schema >>`) an toàn, kiểm soát được rủi ro.

---

## 1. Điều kiện tiên quyết (Pre-checks)

* [ ] Đã kiểm thử toàn bộ chuỗi migration (`V1` -> `V3` -> `V4`...) trên môi trường **Local / Staging trống** có cùng phiên bản PostgreSQL `17.x` và không phát sinh lỗi SQL hoặc cảnh báo bất thường.
* [ ] Đã xác nhận database trên production thực sự trống (chưa có bảng nghiệp vụ và chưa có bảng `flyway_schema_history`).
* [ ] Đã tạo snapshot/backup ban đầu của instance/database production trước khi thao tác.
* [ ] Đã kiểm tra kỹ thông số kết nối (`url`, `user`, `password`, `schemas`), đảm bảo trỏ đúng host/database đích (`jdbc:postgresql://192.168.52.105:5432/ocdb`).
* [ ] Đã tạm khóa hoặc chưa mở traffic từ ứng dụng (`online-courses-api`) ghi dữ liệu vào DB trước khi migration hoàn tất.

---

## 2. Thiết lập biến môi trường (Environment Variables)

Flyway Maven Plugin tự động nhận diện các biến môi trường `FLYWAY_URL`, `FLYWAY_USER`, `FLYWAY_PASSWORD` mà không cần truyền lặp lại qua tham số dòng lệnh `-D`.

### Windows (PowerShell)
```powershell
$env:FLYWAY_URL = "jdbc:postgresql://192.168.52.105:5432/ocdb"
$env:FLYWAY_USER = "manhpd9"
$env:FLYWAY_PASSWORD = "<YOUR_DB_PASSWORD>"
```

### Linux / macOS (Bash / Zsh)
```bash
export FLYWAY_URL="jdbc:postgresql://192.168.52.105:5432/ocdb"
export FLYWAY_USER="manhpd9"
export FLYWAY_PASSWORD="<YOUR_DB_PASSWORD>"
```

> **Lưu ý bảo mật:** Không lưu mật khẩu thật vào file commit lên Git. Sau khi hoàn tất thao tác trên terminal, nên xóa biến môi trường hoặc đóng phiên làm việc (`Remove-Item Env:\FLYWAY_*` trên PowerShell hoặc `unset FLYWAY_URL FLYWAY_USER FLYWAY_PASSWORD` trên Linux/macOS).

---

## 3. Quy trình thực hiện (Execution Steps)

Di chuyển vào thư mục chứa `pom.xml` của `online-courses-api` và thực hiện lần lượt các bước sau:

### Bước 1: Kiểm tra trạng thái hiện tại của DB và danh sách file migration
```bash
mvn flyway:info
```

**Kết quả kỳ vọng:**
* `Database: jdbc:postgresql://192.168.52.105:5432/ocdb`
* `Schema version: << Empty Schema >>`
* Tất cả các migration dự kiến xuất hiện đúng thứ tự và ở trạng thái `Pending`.
* **Lưu ý:** Không chạy `flyway:validate` ở bước này (vì trên DB trống, Flyway mặc định báo lỗi `not applied to database` cho các file `Pending`).

### Bước 2: Chạy migration lên Production
```bash
mvn flyway:migrate
```

**Kết quả kỳ vọng:**
* Log hiển thị `Successfully applied <N> migrations to schema "public"`.
* Kết thúc với `BUILD SUCCESS`.

### Bước 3: Xác minh lịch sử và đối chiếu checksum (Post-migration Verification)
```bash
mvn flyway:info
mvn flyway:validate
```

**Kết quả kỳ vọng:**
* `flyway:info`: Toàn bộ các version chuyển sang `State = Success`, cột `Installed On` có timestamp đầy đủ.
* `flyway:validate`: Trả về `BUILD SUCCESS` (xác nhận checksum giữa file SQL trong source code và bảng `public.flyway_schema_history` khớp hoàn toàn).

### Bước 4: Kiểm tra trực tiếp trên PostgreSQL & khởi động ứng dụng
* [ ] Kết nối vào DB kiểm tra nhanh danh sách bảng (`\dt`), index, sequence, extension và dữ liệu seed (nếu có).
* [ ] Kiểm tra quyền của user ứng dụng (`SELECT`, `INSERT`, `UPDATE`, `DELETE`...) trên các bảng vừa tạo.
* [ ] Khởi động service `online-courses-api` và theo dõi log startup + healthcheck.

---

## 4. Xử lý sự cố & Dọn dẹp (Troubleshooting & Cleanup)

* **Nếu `flyway:migrate` lỗi giữa chừng:**
  1. Dừng deploy ứng dụng ngay lập tức, đọc chi tiết lỗi SQL trong log Maven.
  2. Trên PostgreSQL, các migration DDL/DML chạy trong transaction sẽ tự rollback statement bị lỗi; kiểm tra bảng `public.flyway_schema_history` xem có bản ghi nào `success = false` không.
  3. Vì đây là **DB empty lần đầu** và chưa có dữ liệu người dùng thật, phương án sạch và an toàn nhất nếu lỗi cấu trúc nghiêm trọng là: sửa script trên dev/staging -> kiểm thử lại -> drop/recreate lại DB empty trên production (hoặc restore snapshot) và chạy lại từ Bước 1.

* **Dọn dẹp biến môi trường sau khi chạy xong:**
  * **PowerShell:**
    ```powershell
    Remove-Item Env:\FLYWAY_URL, Env:\FLYWAY_USER, Env:\FLYWAY_PASSWORD
    ```
  * **Linux / macOS:**
    ```bash
    unset FLYWAY_URL FLYWAY_USER FLYWAY_PASSWORD
    ```