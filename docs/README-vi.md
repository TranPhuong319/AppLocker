<div align="center">

  <img width="160" height="160" alt="Biểu tượng AppLocker" src="images/Icon.png" />

  # AppLocker

  **Khóa Ứng Dụng & Bảo Vệ Quyền Riêng Tư Cấp Kernel Trên macOS**

  [![CI](https://github.com/TranPhuong319/AppLocker/actions/workflows/main.yml/badge.svg)](https://github.com/TranPhuong319/AppLocker/actions/workflows/main.yml)
  ![Phiên bản](https://img.shields.io/github/v/release/TranPhuong319/AppLocker)
  [![Bản Beta](https://img.shields.io/github/v/release/TranPhuong319/AppLocker?include_prereleases&label=beta)](https://github.com/TranPhuong319/AppLocker/releases)
  ![Lượt tải](https://img.shields.io/github/downloads/TranPhuong319/AppLocker/total)
  ![Nền tảng](https://img.shields.io/badge/platform-macOS%2014.0%2B-blue?logo=apple)
  ![Swift](https://img.shields.io/badge/Swift-6.0%2B-orange?logo=swift)
  ![Giấy phép](https://img.shields.io/badge/license-Apache%202.0-green)

</div>

<p align="center">
  <b>Ngôn ngữ:</b>
  <a href="../README.md">English</a> |
  Tiếng Việt
</p>

---

## Demo Trực Tiếp

<div align="center">
  <img src="gif/demo.gif" alt="Demo hoạt động của AppLocker" width="85%" style="border-radius: 12px; box-shadow: 0 8px 24px rgba(0,0,0,0.2);" />
  <p><i>Chặn tiến trình tức thì ở tầng Kernel kèm xác thực Touch ID và mở khóa hàng loạt</i></p>
</div>

---

## Câu Chuyện Đằng Sau AppLocker

> *"Mình năm nay 15 tuổi. Mỗi khi cho bạn bè hay người khác mượn máy Mac, mình cần một cách tin cậy để bảo vệ dữ liệu cá nhân và các ứng dụng riêng tư, vì macOS không có sẵn cơ chế khóa từng ứng dụng."*

Bắt đầu từ con số 0 về lập trình hệ thống, mình tự tìm hiểu **Endpoint Security** của Apple và cơ chế xử lý tín hiệu **POSIX** (tham khảo kiến trúc từ các dự án mã nguồn mở như Google Santa). Từ nền tảng đó, mình phối hợp cùng các AI coding agent để xây dựng mã nguồn Swift, gia cố các lớp bảo vệ và xử lý lỗi qua nhiều phiên bản macOS.

---

## Tính Năng Nổi Bật

- **Không Sửa Đổi File Nhị Phân**: Khóa mọi ứng dụng mà không can thiệp file thực thi hay làm hỏng chữ ký số (Code Signature).
- **Chặn Ở Tầng Kernel**: Sử dụng framework **Endpoint Security** của Apple (`NOTIFY_EXEC`, `AUTH_SIGNAL`, và `AUTH_FILE`) bên trong System Extension chạy quyền root.
- **Đóng Băng Tiến Trình Bằng POSIX**: Tạm dừng ứng dụng bằng `SIGSTOP` trước khi cửa sổ kịp hiển thị; cho chạy tiếp bằng `SIGCONT` khi xác thực thành công hoặc hủy bằng `SIGKILL` khi bị từ chối.
- **Xác Thực Sinh Trắc Học & Hệ Thống**: Hỗ trợ Touch ID, Apple Watch hoặc mật khẩu hệ thống qua `LocalAuthentication`.
- **Xác Thực Hàng Loạt Thông Minh**: Tự động gom nhiều ứng dụng bị khóa mở cùng lúc vào một luồng xác thực duy nhất.
- **Chống Can Thiệp Tích Hợp (Anti-Tampering)**: Chặn các tín hiệu dừng/tiếp tục trái phép (`SIGKILL`, `SIGSTOP`, `SIGCONT`) nhắm vào tiến trình đang khóa hoặc daemon bảo mật, đồng thời bảo vệ tệp cấu hình khỏi bị sửa trái phép.
- **Giao Diện Native macOS**: Xây dựng bằng SwiftUI và AppKit, hỗ trợ Dark Mode và đa ngôn ngữ (`en`, `vi`).
- **Hiệu Năng Nhẹ Nhàng**: Cache icon trong bộ nhớ bằng `NSCache` (`AppIconProvider`), tìm kiếm Spotlight có debounce (`NSMetadataQuery`), và cô lập trạng thái UI với `@MainActor`.

---

## Hình Ảnh Giao Diện

| Bảng Điều Khiển Chính | Xác Thực Đơn Lẻ |
| :---: | :---: |
| <img src="images/screenshots/screenshot-main.png" width="460" alt="Bảng Điều Khiển Chính" /> | <img src="images/screenshots/screenshot-auth.png" width="460" alt="Xác Thực Đơn Lẻ" /> |
| **Quản lý danh sách ứng dụng cần khóa** | **Hộp thoại xác thực Touch ID / Mật khẩu** |

| Xác Thực Hàng Loạt | Truy Cập Nhanh Trên Menu Bar |
| :---: | :---: |
| <img src="images/screenshots/screenshot-mutiple-auth.png" width="460" alt="Xác Thực Hàng Loạt" /> | <img src="images/screenshots/screenshot-menubar.png" width="460" alt="Menu Bar" /> |
| **Gom nhóm và xử lý mở khóa nhiều ứng dụng cùng lúc** | **Xem trạng thái và thao tác nhanh trên Menu Bar** |

---

## Kiến Trúc Hệ Thống

AppLocker được tách thành 3 tầng độc lập:

1. **`AppLocker` (Ứng Dụng Chính)**: Giao diện người dùng (SwiftUI + AppKit) quản lý cấu hình theo từng user, `LocalAuthentication`, Menu Bar và hộp thoại Batch Auth trên `@MainActor`.
2. **`ESExtension` (Endpoint Security Daemon)**: System Extension chạy với quyền root, xử lý `NOTIFY_EXEC`, `NOTIFY_EXIT`, và các sự kiện chống can thiệp (`AUTH_SIGNAL`, `AUTH_FILE`).
3. **`Shared` (Core & IPC)**: Định nghĩa giao thức XPC (`ESAppProtocol`, `ESXPCProtocol`), kiểm tra chữ ký số (`CodeSignatureValidator`), trích xuất CDHash (`CDHashHelper`) và ghi log tập trung (`os.Logger`).

### Quy Trình Chặn & Mở Khóa

```mermaid
sequenceDiagram
    autonumber
    actor User as Người dùng
    participant TargetApp as Ứng dụng bị khóa (VD: Safari)
    participant Kernel as macOS Kernel / ES Subsystem
    participant ESExt as ESExtension (Root Daemon)
    participant AppLocker as AppLocker (Ứng dụng chính)

    User->>TargetApp: Mở ứng dụng
    TargetApp->>Kernel: execve()
    Kernel->>ESExt: Sự kiện NOTIFY_EXEC (Có PID > 0 & CDHash)
    ESExt->>TargetApp: POSIX kill(PID, SIGSTOP) [Đóng băng tiến trình]
    ESExt->>AppLocker: XPC notifyBlockedExec(name, path, cdhash, pid)
    AppLocker->>User: Hiển thị Touch ID / Mật khẩu (BatchAuthView)
    alt Xác Thực Thành Công
        User->>AppLocker: Xác thực Touch ID thành công
        AppLocker->>ESExt: XPC processPendingApps(approvedPIDs, rejectedPIDs, rejectionReason)
        ESExt->>TargetApp: POSIX kill(PID, SIGCONT) [Cho phép chạy tiếp]
    else Từ Chối / Hết Thời Gian Chờ
        AppLocker->>ESExt: XPC processPendingApps(approvedPIDs, rejectedPIDs, rejectionReason)
        ESExt->>TargetApp: POSIX kill(PID, SIGKILL) [Buộc dừng tiến trình]
    end
```

### Bảo Mật & Chống Can Thiệp

- **Chặn Tín Hiệu Trái Phép (`AUTH_SIGNAL`)**: Giám sát và từ chối các tín hiệu POSIX bên ngoài (`SIGCONT`, `SIGKILL`, `SIGSTOP`) nhắm vào ứng dụng đang bị đóng băng, `ESExtension`, hoặc `AppLocker`.
- **Bảo Vệ Tệp Cấu Hình (`AUTH_FILE`)**: Ngăn các tiến trình bên ngoài sửa đổi hoặc xóa dữ liệu trong `/Users/Shared/AppLocker`.
- **Xác Thực Tiến Trình Gọi XPC**: Mọi kết nối XPC giữa `AppLocker` và `ESExtension` đều xác minh `audit_token`, chữ ký số và CDHash bằng framework `Security` (`SecCodeCopyGuestWithAttributes` + `SecCodeCheckValidity`).

---

## Yêu Cầu Hệ Thống

- **Hệ Điều Hành**: macOS 14.0 (Sonoma) trở lên.
- **Kiến Trúc Phần Cứng**: Apple Silicon (M1/M2/M3/M4) và Intel (`x86_64`).

> [!NOTE]
> **Lưu Ý Về Entitlements**: Apple yêu cầu tài khoản **Apple Developer Program** trả phí và cấp quyền riêng cho entitlement `com.apple.developer.endpoint-security.client`.
>
> Để phát triển cục bộ hoặc chạy thử từ mã nguồn khi chưa có provisioning profile trả phí, cần tắt **System Integrity Protection (SIP)** (`csrutil disable` trong Recovery Mode đối với Intel, hoặc Reduced Security + `csrutil disable` đối với Apple Silicon) để macOS cho phép đăng ký System Extension.

---

## Cài Đặt & Sử Dụng

### Cách 1: Tải Bản Phát Hành Có Sẵn
1. Tải tệp `.dmg` mới nhất từ mục [Releases](https://github.com/TranPhuong319/AppLocker/releases).
2. Kéo **AppLocker.app** vào thư mục `/Applications`.
3. Mở ứng dụng và làm theo hướng dẫn trên màn hình để cấp quyền System Extension.
4. Xem [Hướng dẫn sử dụng](USAGE-vi.md) để biết chi tiết thiết lập, phím tắt, xử lý sự cố và gỡ cài đặt.

### Cách 2: Tự Build Từ Mã Nguồn
```bash
git clone https://github.com/TranPhuong319/AppLocker.git
cd AppLocker
open AppLocker.xcodeproj
```
1. Chọn scheme `AppLocker` trong Xcode.
2. Nhấn `Command + R` để build và chạy.

---

## Tác Giả

**Trần Phương**
- GitHub: [@TranPhuong319](https://github.com/TranPhuong319)
- Facebook: [@TranPhuong2504](https://facebook.com/tranphuong2504)

*Cảm ơn dự án mã nguồn mở [Santa](https://github.com/google/santa) của Google về các mô hình tham khảo chuẩn mực cho kiến trúc Endpoint Security trên macOS.*

---

## Giấy Phép

Dự án được phát hành theo giấy phép **Apache License 2.0** — xem tệp [LICENSE](../LICENSE) để biết thêm chi tiết.
