# Hướng dẫn sử dụng AppLocker

[ [English](USAGE.md) | Tiếng Việt ]

AppLocker là tiện ích bảo mật native dành cho macOS, giúp chặn lượt khởi chạy ứng dụng ở tầng Kernel và yêu cầu xác thực (Touch ID, Apple Watch hoặc Mật khẩu hệ thống) trước khi ứng dụng được phép chạy.

---

## Yêu cầu hệ thống

- **Phiên bản macOS**: macOS 14.0 (Sonoma) trở lên.
- **Kiến trúc phần cứng**: Apple Silicon (M1/M2/M3/M4) và Intel (`x86_64`).
- **System Integrity Protection (SIP)**: Cần **tắt** nếu chạy System Extension Endpoint Security ở môi trường phát triển cục bộ mà chưa có provisioning profile trả phí từ Apple.

---

## Cài đặt ban đầu

### 1. Tắt System Integrity Protection (SIP)
1. Tắt hoàn toàn máy Mac của bạn.
2. Khởi động vào **Recovery Mode**:
   - **Apple Silicon (M1/M2/M3/M4)**: Nhấn giữ **Nút nguồn** cho đến khi hiện *"Loading startup options"* -> chọn **Options > Continue** -> vào **Utilities > Startup Security Utility** -> chọn ổ đĩa khởi động -> chọn **Reduced Security**.
   - **Intel Mac**: Nhấn giữ `⌘ + R` ngay sau khi bật nguồn cho đến khi logo Apple xuất hiện.
3. Trên thanh menu phía trên, mở **Utilities > Terminal**.
4. Chạy lệnh:
   ```bash
   csrutil disable
   ```
5. Khởi động lại máy Mac.

### 2. Bật System Extension
1. Kéo `AppLocker.app` vào thư mục `/Applications` và mở ứng dụng.
2. Khi có thông báo yêu cầu, cho phép cài đặt System Extension.
3. Mở **System Settings > Privacy & Security** (Cài đặt hệ thống > Quyền riêng tư & Bảo mật).
4. Cuộn xuống mục **Security** (Bảo mật) và bấm **Allow** (Cho phép) cạnh thông báo phần mềm từ nhà phát triển *"Tran Phuong"*.

---

## Quản lý các ứng dụng bị khóa

Mở cửa sổ quản lý bất kỳ lúc nào bằng cách bấm vào biểu tượng **AppLocker** trên thanh menu macOS và chọn **Manage the application list…** (hoặc nhấn `⌃ + ⇧ + ⌘ + L`).  
*(Lưu ý: Mở cửa sổ quản lý yêu cầu xác thực.)*

<div align="center">
  <img src="images/screenshots/screenshot-main.png" width="80%" alt="Giao diện chính quản lý ứng dụng" />
  <p><i>Cửa sổ quản lý danh sách ứng dụng đã khóa</i></p>
</div>

### Khóa ứng dụng
1. Trong cửa sổ chính của AppLocker, bấm nút **`+`** ở thanh công cụ.
2. Chọn ứng dụng từ danh sách **Applications** hoặc **System Applications**.
3. Hoặc bấm **Select Other Applications…** để chọn bất kỳ gói `.app` nào qua Finder.
4. Bấm **Lock** để kích hoạt bảo vệ.

### Mở khóa ứng dụng
1. Bấm nút **`-` (Xóa)** bên cạnh ứng dụng trong danh sách đã khóa.
2. Ứng dụng sẽ được đưa vào **Danh sách chờ mở khóa** (*Unlock Waiting List*).
3. Bấm vào thanh thông báo phía dưới (*"Waiting to unlock N application(s)..."*).
4. Kiểm tra danh sách chờ và bấm **Unlock** để xác nhận gỡ khóa.

---

## Khởi chạy ứng dụng bị khóa

1. Mở bất kỳ ứng dụng bị khóa nào như bình thường (qua Finder, Dock, Spotlight hoặc Launchpad).
2. AppLocker chặn và đóng băng tiến trình ở tầng Kernel trước khi cửa sổ kịp hiển thị.
3. Hộp thoại xác thực xuất hiện yêu cầu **Touch ID**, **Apple Watch** hoặc **Mật khẩu macOS**:
   - **Xác thực đơn lẻ**: Hiển thị khi mở từng ứng dụng bị khóa.
   - **Xác thực hàng loạt (Batch Auth)**: Hiển thị khi mở nhiều ứng dụng bị khóa cùng lúc, gom thành một lượt duyệt duy nhất.
4. Khi xác thực thành công, tiến trình tiếp tục chạy (`SIGCONT`). Khi hủy hoặc thất bại, tiến trình bị dừng an toàn (`SIGKILL`).

| Xác thực đơn lẻ | Xác thực hàng loạt (Batch Auth) |
| :---: | :---: |
| <img src="images/screenshots/screenshot-auth.png" width="380" alt="Hộp thoại xác thực đơn lẻ" /> | <img src="images/screenshots/screenshot-mutiple-auth.png" width="380" alt="Xác thực hàng loạt" /> |

---

## Phím tắt & Điều khiển trên Menu Bar

<div align="center">
  <img src="images/screenshots/screenshot-menubar.png" width="50%" alt="Menu Bar AppLocker" />
  <p><i>Thao tác nhanh trên thanh Menu Bar</i></p>
</div>

| Phím tắt mặc định | Thao tác Menu | Mô tả |
| :--- | :--- | :--- |
| `⌃ + ⇧ + ⌘ + L` | **Manage the application list…** | Mở cửa sổ quản lý danh sách ứng dụng (yêu cầu xác thực). |
| `⌃ + ⌥ + ⌘ + L` | **Resume Protection** | Kích hoạt lại bảo vệ (chỉ hiển thị và hoạt động khi đang tạm dừng bảo vệ). |
| `⌘ + ,` | **Settings…** | Mở Cài đặt để chỉnh phím tắt, thông báo, cập nhật và giao diện. |
| — | **Check for Updates…** | Kiểm tra bản cập nhật thủ công. |
| — | **About AppLocker** | Xem phiên bản hiện tại và thông tin nhà phát triển. |
| — | **Uninstall AppLocker…** | Hủy ủy quyền System Extension, gỡ background agent, xóa cấu hình của tất cả người dùng và chuyển AppLocker vào Thùng rác. |
| `⌥` (Giữ) | **Reset AppLocker…** | Đặt lại cài đặt và xóa danh sách ứng dụng bị khóa cho người dùng hiện tại (yêu cầu xác thực). |

> [!TIP]
> **Tùy chỉnh phím tắt**: Bạn có thể đổi hoặc khôi phục phím tắt mặc định bất kỳ lúc nào tại **Settings (`⌘,`) -> General -> Keyboard Shortcuts**.

---

## Gỡ cài đặt

Để gỡ bỏ hoàn toàn AppLocker, System Extension, background agent và tệp cấu hình:

### Cách khuyên dùng (Gỡ cài đặt tự động)
1. Bấm vào biểu tượng **AppLocker** trên thanh menu macOS.
2. Chọn **Uninstall AppLocker…**.
3. Xác nhận hộp thoại. AppLocker sẽ tự động:
   - Hủy ủy quyền và gỡ tải Endpoint Security System Extension (yêu cầu quyền Admin).
   - Hủy đăng ký background agent (`SMAppService`).
   - Xóa các tệp cấu hình trong `/Users/Shared/AppLocker` của tất cả người dùng.
   - Di chuyển `AppLocker.app` vào Thùng rác.

### Dọn dẹp thủ công
Nếu bạn đã xóa `AppLocker.app` thủ công trước đó:
1. Xóa các tệp cấu hình còn sót lại (và file LaunchAgent cũ nếu từng cài các phiên bản trước):
   ```bash
   sudo rm -rf /Users/Shared/AppLocker
   rm -f ~/Library/LaunchAgents/com.TranPhuong319.AppLocker.agent.plist
   ```
2. *(Tùy chọn)* Bật lại System Integrity Protection (SIP) nếu không còn nhu cầu tắt:
   - Khởi động vào **Recovery Mode** -> **Utilities > Terminal**.
   - Chạy `csrutil enable` và khởi động lại máy Mac.

---

## Xử lý sự cố & Đặt lại

### System Extension bị chặn
- Kiểm tra SIP đã tắt (`csrutil status` trong Terminal trả về `System Integrity Protection status: disabled.`).
- Vào **System Settings > Privacy & Security** và cho phép System Extension tại mục **Security**.

### Đặt lại cấu hình
> [!WARNING]
> Thao tác đặt lại sẽ xóa vĩnh viễn cài đặt và danh sách ứng dụng bị khóa của **người dùng hiện tại**. (Để xóa cấu hình của tất cả người dùng, hãy dùng **Uninstall AppLocker…**.)

Để khôi phục AppLocker về mặc định:
1. Nhấn giữ phím `⌥` khi bấm vào biểu tượng **AppLocker** trên thanh menu.
2. Chọn **Reset AppLocker…** và xác thực.
3. Hoặc xóa thủ công thư mục cấu hình của user tại `/Users/Shared/AppLocker/<UID>` (hoặc xóa toàn bộ cấu hình bằng `sudo rm -rf /Users/Shared/AppLocker`).
