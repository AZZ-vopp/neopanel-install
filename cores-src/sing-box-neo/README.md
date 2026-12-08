# sing-box-neo — sing-box làm đủ như node Xray (GĐ 25.1)

Bản vá trên **sing-box v1.14.7** (đúng bản ghim trong `scripts/core-versions.env`). Node sing-box chỉ dùng bản này khi
admin bật **"Core NeoPanel"** cho node đó; mặc định mọi node chạy sing-box chính thức.

**File cấu hình giữ đúng định dạng chính thức** — bản chính thức chạy được chính file đó (đã kiểm `sing-box check` với
cả hai bản), nên quay về chỉ cần đổi binary. Mọi thứ riêng của neo nằm trong **biến môi trường** do agent đặt (systemd
drop-in `/etc/systemd/system/sing-box.service.d/neo.conf` → `EnvironmentFile=/etc/neonode/sing-box-neo.env`):

| Biến | Ý nghĩa |
|---|---|
| `NEO_API` | `127.0.0.1:<cổng>` — bật neo và API cục bộ. Chỉ nhận địa chỉ loopback; không có biến này binary chạy y như bản chính thức |
| `NEO_API_SECRET` | bắt buộc khi có `NEO_API` (≥ 16 ký tự). Mọi request phải có `Authorization: Bearer <secret>` (so sánh thời gian hằng) |
| `NEO_STATE` | file JSON `{"speeds": {"u12": 5}, "blocks": {"u12": ["1.2.3.4"]}}` đọc lúc khởi động, để tốc độ và IP chặn có hiệu lực ngay từ kết nối đầu tiên. File hỏng chỉ ghi cảnh báo, core vẫn chạy |

## Bản vá làm gì

| File | Thay đổi |
|---|---|
| `experimental/neo/` (mới) | Bộ theo dõi kết nối (`router.AppendTracker`, cùng cơ chế với thống kê V2Ray API của sing-box) bọc mọi kết nối TCP / UDP có tên khách trong metadata: **đếm byte lên / xuống theo khách**; **token bucket theo khách** dùng chung mọi kết nối, lên / xuống riêng, burst ~1 giây — đúng thuật toán của xray-neo; **IP nguồn đang online** (còn kết nối hoặc vừa đóng < 90 giây); đóng kết nối của khách bị xoá / đổi mật khẩu / IP bị chặn. API HTTP cục bộ (`api.go`). Unit test Go |
| `route/route.go` | 2 chỗ × 3 dòng: trước khi định tuyến, từ chối kết nối của khách đã bị xoá khỏi inbound qua API (kể cả trên phiên QUIC cũ của Hysteria2 / TUIC) và IP đã bị chặn của khách |
| `box.go` | Tạo dịch vụ neo khi có `NEO_API` |
| `protocol/{vless,vmess,trojan,shadowsocks,hysteria2,tuic,anytls}/` | Mỗi giao thức: `neo.go` (mới) thay danh sách khách bằng `UpdateUsers` sẵn có của giao thức, không restart, kết nối khách khác không bị ngắt; trong `inbound.go` thêm 1 trường + 1 dòng khởi tạo và đổi 2 dòng đọc tên khách sang `neoSlots.Get` — danh sách khách chỉ nối thêm nên số thứ tự khách mà dịch vụ đã xác thực luôn chỉ đúng người, kể cả khi đang đổi danh sách |

Không giao thức nào phải restart khi đổi khách (`GET /neo/status` báo `"hot": true` cho từng inbound).

## API cục bộ

Tất cả cần `Authorization: Bearer $NEO_API_SECRET`; sai / thiếu → 401.

| Lệnh | Việc |
|---|---|
| `GET /neo/status` | phiên bản, danh sách inbound (`tag`, `type`, `hot`), số khách / mức tốc độ / chặn |
| `GET /neo/traffic[?reset=1]` | `{"users": {"u12": {"up": …, "down": …}}}` (byte; `up` = từ khách); `reset=1` đọc rồi đưa về 0 |
| `GET /neo/online` | `{"users": {"u12": ["1.2.3.4", …]}}` |
| `PUT /neo/speeds` | thay bảng tốc độ `{"u12": 5}` (Mbps mỗi chiều, 0 / thiếu = không giới hạn). Kết nối đang mở đổi tốc độ ngay qua bucket dùng chung; khách trước đó không giới hạn thì kết nối cũ bị đóng để mở lại có giới hạn |
| `PUT /neo/blocks` | thay danh sách IP chặn `{"u12": ["1.2.3.4"]}` — đóng ngay kết nối từ IP đó |
| `PUT /neo/users/{tag}` | thân = mảng `users` của inbound đúng như trong file cấu hình → `{"users", "added", "removed", "closed"}` |

Panel không bao giờ đưa cổng / secret này vào config hay link sub; luật định tuyến của node chặn cổng API như cổng Clash API.

## Build

```bash
# mã nguồn sạch đúng tag (không bị sửa — script chép sang thư mục tạm rồi mới vá)
git clone --depth 1 --branch v1.14.7 https://github.com/SagerNet/sing-box sing-box-src
(cd sing-box-src && go mod download)                # một lần, cần mạng
scripts/sing-box-neo/build.sh sing-box-src dist     # không cần mạng: GOPROXY=off
```

Ra `dist/sing-box-neo-linux-amd64`, `dist/sing-box-neo-linux-arm64` và in SHA-256. Cờ = bản phát hành chính thức
(`release/DEFAULT_BUILD_TAGS_OTHERS`, `release/LDFLAGS`, `-trimpath -s -w`, CGO tắt) + `-buildid=` rỗng, `-buildvcs=false`,
`GOAMD64=v1` / `GOARM64=v8.0`; version `1.14.7-neo2` (`sing-box version` có chữ `neo` — agent nhận ra bản sửa đổi qua
đó). **Tái lập được**: cùng phiên bản Go + cùng mã nguồn ra cùng SHA-256 (đã kiểm 2 lần build với cache Go khác nhau, và
bản build trong Docker). `RUN_TESTS=1` chạy unit test trước; `GOOS_EXTRA=darwin` build thêm bản macOS để thử trên máy dev.
`scripts/build-dist.sh` tự gọi script này khi có Go và `SINGBOX_SRC`; `Dockerfile` build nó trong ảnh (GĐ 25.3).

SHA-256 (Go 1.27.0) — ghi trong `scripts/core-versions.env` (`SINGBOX_NEO_*`):

| File | SHA-256 |
|---|---|
| `sing-box-neo-linux-amd64` | `cc05642d6b007bd6d58e55b9eddfab7df1ea3e3dac1f425b961864c3d924866b` |
| `sing-box-neo-linux-arm64` | `bc5eecda0d84ca46bb7c8efabdf5a130000b3d393e182831080a53afa9a2e6db` |

Lịch sử: `1.14.7-neo1` (GĐ 25) — amd64 `b9a3eafe…6efb9`, arm64 `ce65913f…512ff`. `1.14.7-neo2` (GĐ 26.5): `limitConn` /
`limitPacketConn` chuyển tiếp `HandshakeSuccess` / `HandshakeFailure` về inbound — trước đó khách AnyTLS **bị giới hạn tốc
độ** không nhận SYNACK và mihomo ngắt phiên sau ~3 giây (unit test `TestHandshakeReachesInboundThroughLimit`). Node đang
chạy neo1 tự lên neo2 khi panel được nâng cấp: panel thấy `core_sha256` agent báo khác SHA-256 của bản nó phục vụ nên gửi
lại `core_update`, agent tải, kiểm, đổi binary (giữ `sing-box.official`), restart sing-box một lần.

## Lên bản sing-box mới

1. Clone tag mới, `go mod download`.
2. Vá thử: `cd sing-box-src-new && git apply --check ../scripts/sing-box-neo/sing-box-neo-v1.14.7.patch`. Lỗi thì sửa tay
   đúng các chỗ trong bảng trên (thường chỉ ngữ cảnh của `route/route.go` hoặc `inbound.go` của một giao thức), rồi tạo
   lại file vá: `git add -N experimental/neo protocol/*/neo*.go && git diff > sing-box-neo-v<bản mới>.patch`, sửa
   `SINGBOX_NEO_BASE` trong `build.sh`. Kiểm lại: giao thức mới còn đặt `metadata.User` từ tên khách và còn `UpdateUsers`.
3. `RUN_TESTS=1 scripts/sing-box-neo/build.sh sing-box-src-new dist` — unit test phải qua.
4. Chạy lab `tests/infra` (kịch bản `v`): GB theo khách từng giao thức, thêm / xoá khách không restart,
   giới hạn thiết bị, tốc độ 5 Mbps cả TCP lẫn Hysteria2 / TUIC, hết GB → 1 Mbps.
5. Ghi `SINGBOX_NEO_VERSION` + SHA-256 mới vào `scripts/core-versions.env`, cùng lúc nâng `SINGBOX_VERSION` (node chính
   thức và node neo dùng chung định dạng cấu hình), sửa `SINGBOX_TAG` + `SINGBOX_COMMIT` trong `scripts/docker-cores.sh`, commit.
