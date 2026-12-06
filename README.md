# AutoTFT iOS

## Build
GitHub Actions (xem .github/workflows/build.yml) hoặc Theos trên Mac. Lấy AutoTFT.dylib rồi tiêm bằng Sideloadly.
Bật iTunes File Sharing để copy file vào Documents/AutoTFT.

## Menu
- Auto Roll: bật/tắt lăn, tiết kiệm vàng, mốc vàng, độ trễ giữa 2 lần lăn.
- Auto Mua: bật/tắt mua, độ khớp, chu kỳ quét, danh sách tướng đang mua.
- Đội Hình: danh sách đội hình từ comps.json. Chạm Chọn để thay toàn bộ tướng Auto Mua.
- Cài Đặt: SNAP (lưu frame.png), nạp lại config.
- Thu gọn: thu thành nút T, chạm để mở lại. Kéo thanh tiêu đề để di chuyển.

## Dữ liệu đội hình (comps.json)
MetaTFT không có API công khai, nên tool KHÔNG tự gọi MetaTFT. Định dạng Documents/AutoTFT/comps.json:

    [{"name": "True Damage", "champions": ["Kennen", "Ekko", "Senna"]}]

Tên trong "champions" phải trùng tên file template (templates/Kennen.png).
Để nút Cập nhật hoạt động: đặt "compsURL" trong config.json trỏ tới file comps.json bạn tự host
(ví dụ raw GitHub do script của bạn tạo từ MetaTFT).

## Chỉnh lần đầu
Bấm SNAP -> mở frame.png -> sửa slots/gold/reroll trong config.json theo UI mobile -> cắt ảnh tướng vào templates/.
