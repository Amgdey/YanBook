import SwiftUI

struct LegalAgreementView: View {
    let isFirstLaunch: Bool
    var onAccept: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("砚书用户协议与免责声明")
                            .font(.appTitle3.bold())
                        Text("生效日期：2026年12月")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }

                    section(
                        title: "一、软件性质说明",
                        content: "砚书（YanBook，以下简称「本软件」）是一款本地电子书阅读排版与自定义内容解析工具。本软件本身不提供、不存储、不上传、不分发任何小说、漫画或其他受版权保护的内容，亦不内置任何第三方盗版书源。"
                    )

                    section(
                        title: "二、书源与内容责任",
                        content: "本软件所展示的网络内容均由用户自行导入、编辑或配置的书源规则从公开网络实时解析获取。用户在使用书源功能时，应自觉遵守所在国家及地区的法律法规，尊重原作者与版权方的合法权益。因用户自行导入书源或浏览第三方网站内容所引发的一切版权、合规或其他法律纠纷，均由用户自行承担全部责任，本软件及开发者不承担任何直接或连带责任。"
                    )

                    section(
                        title: "三、隐私与本地数据",
                        content: "您的书架记录、阅读进度、书源规则、自定义字体及章节缓存均仅保存在您的设备本地。本软件不设中心化内容服务器，不会收集、上传或向第三方共享您的个人隐私信息或阅读记录。"
                    )

                    section(
                        title: "四、免责声明",
                        content: "1. 第三方网站的可用性、内容准确性、排版完整性及广告信息均不受本软件控制，本软件不对第三方内容作任何明示或暗示的担保。\n2. 因网络故障、第三方站点规则变更、设备存储异常等不可控因素导致的阅读中断或本地数据丢失，开发者不承担赔偿责任，建议您定期自行备份重要书源。\n3. 若您认为第三方站点存在侵权内容，请直接联系对应站点处理并立即停止使用相关书源。"
                    )

                    section(
                        title: "五、协议确认",
                        content: "点击「同意并继续」即表示您已充分阅读、理解并同意接受本用户协议与免责声明的全部条款；若您不同意本协议任何内容，请停止使用并退出本软件。"
                    )
                }
                .padding(20)
            }
            .navigationTitle(isFirstLaunch ? "欢迎使用砚书" : "用户协议与免责声明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isFirstLaunch {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isFirstLaunch {
                    VStack(spacing: 10) {
                        Divider()
                        HStack(spacing: 12) {
                            Button(role: .destructive) {
                                exit(0)
                            } label: {
                                Text("不同意并退出")
                                    .font(.appSubheadline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                onAccept?()
                            } label: {
                                Text("同意并继续")
                                    .font(.appSubheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                    .background(.bar)
                }
            }
        }
        .interactiveDismissDisabled(isFirstLaunch)
    }

    private func section(title: String, content: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.appHeadline)
            Text(content)
                .font(.appSubheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(5)
        }
    }
}
