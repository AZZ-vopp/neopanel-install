# NeoPanel — cài trên aaPanel

Bộ cài NeoPanel (panel bán VPN) cho VPS có **aaPanel**, không cần Docker. Panel chạy như một service của hệ thống. Nó dùng
Nginx và MySQL cài từ App Store của aaPanel. Repo này chỉ chứa bộ cài và các file chạy đã build sẵn (trong
[Releases](../../releases)), không có mã nguồn panel.

## Yêu cầu

- VPS Linux 64-bit (amd64 hoặc arm64), RAM từ 1 GB, đã cài [aaPanel](https://www.aapanel.com).
- Một tên miền trỏ về IP của VPS (bản ghi A).
- Trong aaPanel → **App Store**, cài:
  - **Nginx** (bản nào cũng được).
  - **MySQL 8.0 hoặc 8.4**. MariaDB và MySQL 5.7 **không** dùng được.

## Cài đặt

1. **Thêm website**: aaPanel → **Website** → **Add site**.
   - Domain: tên miền của panel, ví dụ `panel.tenmien.com`.
   - PHP version: **Static** (thuần tĩnh).
   - Database: để **No** (tạo riêng ở bước 2).
2. **Tạo database**: aaPanel → **Databases** → **Add database**.
   - Đặt tên database, user, mật khẩu (nên bấm tạo mật khẩu ngẫu nhiên).
   - Ghi lại cả ba.
3. **Chạy lệnh cài**: mở SSH vào VPS bằng tài khoản root, rồi dán lệnh:

   ```bash
   bash <(curl -fsSL https://raw.githubusercontent.com/AZZ-vopp/neopanel-install/main/install.sh)
   ```

   Nhập tên miền và thông tin database khi được hỏi. Bộ cài sẽ:
   - kiểm tra aaPanel, Nginx và phiên bản MySQL;
   - tải panel bản mới nhất và kiểm tra SHA-256;
   - cài vào `/opt/neopanel-app` và tạo service `neopanel`;
   - đặt reverse proxy vào mục **URL rewrite** của website;
   - in ra **email và mật khẩu admin đầu tiên**. Mật khẩu chỉ hiện một lần, hãy lưu lại.
4. **Bật HTTPS**: aaPanel → **Website** → tên miền → **SSL** → **Let's Encrypt**.
   - Chọn tên miền → **Apply**.
   - Bật **Force HTTPS**.
5. Mở `https://tên-miền/admin` và đăng nhập. Danh sách **Thiết lập panel** trên trang Tổng quan dẫn anh qua các bước
   còn lại: đổi mật khẩu, thêm node, cấu hình thanh toán…

Cài không hỏi gì (dùng cho script):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/AZZ-vopp/neopanel-install/main/install.sh) \
  --domain panel.tenmien.com --db-name neopanel --db-user neopanel --db-pass 'MẬT_KHẨU_DB'
```

Thêm `--port 8090` nếu cổng 8080 đã bận, và `--admin-email` nếu muốn đổi email admin.

## Quản lý: lệnh `neopanel`

Gõ `neopanel` để mở menu: trạng thái, khởi động lại, xem log, **cập nhật**, đặt lại mật khẩu admin, dừng/chạy, gỡ cài đặt.
Mỗi chức năng cũng có lệnh riêng:

| Lệnh | Việc |
|---|---|
| `neopanel update` | Lên bản mới nhất. Nếu bản mới không chạy, tự quay về bản cũ |
| `neopanel admin-password` | Đặt mật khẩu mới cho một tài khoản admin |
| `neopanel status` / `neopanel restart` / `neopanel log` | Xem trạng thái, khởi động lại, xem log |
| `neopanel uninstall` | Gỡ panel. Database trong aaPanel **giữ nguyên** |

**Cập nhật ngay trên web** (từ 2.10.1): Admin → **Cài đặt** → **Chung** → thẻ **Cập nhật panel** → bấm **Cập nhật lên vX.Y.Z**.
Panel không có quyền root nên chỉ ghi một yêu cầu. Service root `neopanel-update.path` (bộ cài tạo sẵn) thấy yêu cầu thì
chạy `neopanel update`, cũng kiểm SHA-256 và tự quay về bản cũ nếu bản mới lỗi. Nhật ký lần cập nhật gần nhất hiện ngay
trong thẻ đó (file `/opt/neopanel-app/update/log.txt`).

Đang dùng 2.10.0 (chưa có nút): chạy một lần lệnh dưới đây trên máy chủ. Từ đó cập nhật được trên web.

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/AZZ-vopp/neopanel-install/main/install.sh) update
```

## Thư mục và file

| Đường dẫn | Nội dung |
|---|---|
| `/opt/neopanel-app/.env` | Cấu hình: kết nối database, cổng… Sửa xong thì `systemctl restart neopanel` |
| `/opt/neopanel-app/data/backups` | Bản sao lưu database panel tự tạo mỗi ngày (xem / tải ở Admin → Cài đặt → Sao lưu) |
| `/opt/neopanel-app/dist` | File cho node do admin tải lên (ghi đè file có sẵn trong `dist-image`) |
| `/www/server/panel/vhost/rewrite/<tên-miền>.conf` | Reverse proxy, xem/sửa ở aaPanel → Website → URL rewrite |

## Cài node VPN

Trong trang admin: **Node VPN** → **Thêm node** → copy **Lệnh cài**, rồi dán lệnh đó vào VPS làm node. Bộ cài node nằm ở
[AZZ-vopp/neonode](https://github.com/AZZ-vopp/neonode).

## Lỗi hay gặp

- **"MariaDB" / "MySQL quá cũ"**: gỡ MariaDB hoặc MySQL 5.7 trong App Store, cài MySQL 8.0 hoặc 8.4, tạo lại database.
- **"aaPanel chưa có website"**: làm bước 1 trước, đúng tên miền đã nhập.
- **502 Bad Gateway**: panel chưa chạy. Gõ `neopanel log` để xem lỗi, `neopanel restart` để chạy lại.
- **Dùng Cloudflare (mây cam)**: đặt SSL/TLS của Cloudflare ở chế độ **Full (strict)** sau khi đã có chứng chỉ Let's Encrypt.

## Giấy phép các core

`xray-neo` và `sing-box-neo` là bản sửa của [Xray-core](https://github.com/XTLS/Xray-core) (MPL-2.0) và
[sing-box](https://github.com/SagerNet/sing-box) (GPL-3.0). Phần vá và cách build nằm trong thư mục [`cores-src`](cores-src).
Phiên bản gốc và SHA-256 của file build ra ghi ở `cores-src/core-versions.env`. Build lại sẽ ra đúng các file đó.
