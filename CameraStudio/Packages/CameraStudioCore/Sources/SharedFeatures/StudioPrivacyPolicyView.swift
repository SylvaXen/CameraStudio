import SharedContracts
import SwiftUI

/// 两个平台共享本地隐私说明。正式发布时通过构建设置补充公开政策网址。
public struct StudioPrivacyPolicyView: View {
    let language: StudioLanguage

    public init(language: StudioLanguage) { self.language = language }

    private var publicURL: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CameraStudioPrivacyPolicyURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(language.text("CameraStudio 在当前设备上处理照片。应用无需账号，不上传照片、拍摄信息或调整记录，也不进行追踪。"))
                Text(language.text("USB 和照片访问用于浏览连接的 Nikon 相机及导入照片。图库存储原片副本和调整记录，语言及外观偏好也保存在本机。"))
                Text(language.text("人像工具在本机定位脸部特征。定位结果只用于当前图像处理，不上传，也不写入图库。"))
                Text(language.text("你可以选择导出位置和保留的照片元数据。导出文件可能包含拍摄时间、相机信息或位置。"))
                if let publicURL { Link(language.text("在线隐私政策"), destination: publicURL) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }
}
