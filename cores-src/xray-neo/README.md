# xray-neo — Xray-core với giới hạn tốc độ theo khách (GĐ 24.1)

Bản vá nhỏ trên **Xray-core v26.11.9** (đúng bản ghim trong `scripts/core-versions.env`). Node chỉ dùng bản này khi
admin bật "Giới hạn tốc độ (Xray sửa đổi)" cho node đó; mặc định mọi node chạy Xray chính thức.

## Bản vá làm gì

| File | Thay đổi |
|---|---|
| `common/neospeed/` (mới) | Token bucket theo **email khách**, mỗi chiều (lên / xuống) một bucket, **dùng chung cho mọi kết nối** của khách đó (mở 10 kết nối vẫn chỉ được đúng tốc độ gói). Dồn tối đa ~1 giây tốc độ (burst). 0 = không giới hạn. Unit test Go (`go test ./common/neospeed/`) |
| `infra/conf/policy.go` | Đọc thêm `uplinkMbps` / `downlinkMbps` trong `policy.levels.<level>` (Mbps = 10^6 bit/s) vào bảng tốc độ của `neospeed`. **Không thêm trường protobuf** — bản chính thức đọc cùng file cấu hình thì bỏ qua 2 trường này (đã kiểm `xray run -test` với 26.11.9 chính thức) |
| `app/dispatcher/default.go`, `neospeed.go` | Bọc link của khách ở dispatcher — đúng chỗ Xray gắn bộ đếm lưu lượng theo email (`getLink` cho VMess / Trojan / Shadowsocks / mux, `WrapLink` cho VLESS kể cả REALITY + Vision) nên áp cho mọi giao thức và cả khách đi qua relay. Bọc nằm **bên trong** bộ đếm nên thống kê lưu lượng giữ nguyên. Khách có giới hạn thì tắt `splice` (copy trong kernel bỏ qua lớp bọc) cho kết nối đó |
| `core/core.go` | `xray version` in `neo-speed1` — agent nhận ra bản sửa đổi qua chữ `neo` |

Khách đổi level (đổi gói, hết GB → mức chậm, gia hạn) được panel gỡ + thêm lại qua API; kết nối mới đầu tiên với level mới
cập nhật bucket dùng chung nên cả kết nối đang mở cũng đổi tốc độ, Xray không khởi động lại.

## Build

```bash
# mã nguồn sạch đúng tag (không bị sửa — script chép sang thư mục tạm rồi mới vá)
git clone --depth 1 --branch v26.11.9 https://github.com/XTLS/Xray-core xray-src
(cd xray-src && go mod download)            # một lần, cần mạng
scripts/xray-neo/build.sh xray-src dist     # không cần mạng: GOPROXY=off
```

Ra `dist/xray-neo-linux-amd64`, `dist/xray-neo-linux-arm64` và in SHA-256. Cờ: `CGO_ENABLED=0 -trimpath -buildvcs=false
-ldflags "-s -w -buildid="` — **tái lập được**: cùng phiên bản Go + cùng mã nguồn ra cùng SHA-256 (đã kiểm 2 lần build với
cache Go khác nhau). `RUN_TESTS=1` chạy unit test trước; `GOOS_EXTRA=darwin` build thêm bản macOS để thử trên máy dev.
`scripts/build-dist.sh` tự gọi script này khi có Go và `XRAY_SRC` (bỏ qua kèm thông báo nếu thiếu).

SHA-256 đã build (Go 1.27.0) — ghi trong `scripts/core-versions.env` (`XRAY_NEO_*`):

| File | SHA-256 |
|---|---|
| `xray-neo-linux-amd64` | `86fe7d6fa5db43528f6b17d9befec34414b515e096a3f18571bcf1693dc9b8cb` |
| `xray-neo-linux-arm64` | `3c2cddbea2fe17badb8c317848a477f9dace68f5096397c224b4502a13c88a7f` |

## Lên bản Xray mới

1. Clone tag mới, `go mod download`.
2. Vá thử: `cd xray-src-new && git apply --check ../scripts/xray-neo/xray-neo-v26.11.9.patch`. Lỗi thì sửa tay đúng 4 chỗ
   trong bảng trên (thường chỉ `default.go` đổi ngữ cảnh), rồi tạo lại file vá: `git add -N common/neospeed
   app/dispatcher/neospeed*.go && git diff > xray-neo-v<bản mới>.patch`, sửa `XRAY_NEO_BASE` trong `build.sh`.
   Kiểm lại: bản mới còn gắn bộ đếm user ở `getLink` / `WrapLink` không, còn `CanSpliceCopy` không.
3. `RUN_TESTS=1 scripts/xray-neo/build.sh xray-src-new dist` — unit test phải qua.
4. Chạy lab `tests/infra` (kịch bản tốc độ `t`, `NEOLAB_XRAY_NEO=dist/xray-neo-linux-arm64 tests/infra/run.sh t`): đo
   5 Mbps trực tiếp / qua relay / 4 kết nối, hết GB → 1 Mbps, đổi gói áp nóng.
5. Ghi `XRAY_NEO_VERSION` + SHA-256 mới vào `scripts/core-versions.env`, cùng lúc nâng `XRAY_VERSION` (node chính
   thức và node neo nên cùng bản để config panel sinh ra hợp với cả hai), commit.
