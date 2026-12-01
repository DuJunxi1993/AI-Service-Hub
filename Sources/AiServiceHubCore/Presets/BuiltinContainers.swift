import Foundation

/// 内置容器模板
///
/// 描述一些常见的本地 Docker 服务：显示名、图标、WebUI 地址、日志来源……
///
/// 「添加服务」向导里可以直接选这些模板，也可以从**正在运行的**容器里挑；
/// 挑中的容器若能匹配到某个模板，就自动填好默认配置
/// （显示名、图标、WebUI 地址）。
///
/// 模板本身**不创建容器** —— 本程序只管理已存在的容器。
public enum BuiltinContainer: String, CaseIterable, Identifiable, Codable, Sendable {
    case napCat
    case snowLuma

    public var id: String { rawValue }

    /// 模板标识（写进 `ServiceDescriptor.presetIdentifier`）
    public var identifier: String { "preset.container.\(rawValue)" }

    /// 显示名
    public var displayName: String {
        switch self {
        case .napCat: return "NapCat"
        case .snowLuma: return "SnowLuma"
        }
    }

    /// SF Symbol
    public var iconSymbol: String {
        switch self {
        case .napCat: return "shippingbox.fill"
        case .snowLuma: return "snowflake"
        }
    }

    /// 强调色
    public var accent: RGBAColor {
        switch self {
        case .napCat: return RGBAColor(red: 0.25, green: 0.72, blue: 0.85)
        case .snowLuma: return RGBAColor(red: 0.45, green: 0.62, blue: 0.95)
        }
    }

    /// 默认容器名（用户还没选容器时用来占位）
    public var defaultContainerName: String {
        switch self {
        case .napCat: return "napcat"
        case .snowLuma: return "snowluma"
        }
    }

    /// 容器名里出现这些片段就算匹配
    public var containerNameHints: [String] {
        switch self {
        case .napCat: return ["napcat"]
        case .snowLuma: return ["snowluma"]
        }
    }

    /// 镜像名里出现这些片段就算匹配
    public var imageHints: [String] {
        switch self {
        case .napCat: return ["napcat"]
        case .snowLuma: return ["snowluma"]
        }
    }

    /// 容器**内部**的 WebUI 端口
    ///
    /// 注意是容器内的端口，不是宿主端口 —— 宿主端口由用户在 docker 侧
    /// 指定（`-p 8080:5099`），随时会变。运行时用
    /// `DockerContainer.hostPort(forContainerPort:)` 从实际发布的端口映射里
    /// 换算成宿主端口。
    ///
    /// `nil` 表示地址只能从日志里解析（NapCat 的地址带 token）。
    public var webUIContainerPort: Int? {
        switch self {
        case .napCat: return nil
        case .snowLuma: return 5099
        }
    }

    /// 存放 WebUI 端口的环境变量名
    ///
    /// 用户可以改容器内部的端口（`-e SNOWLUMA_WEBUI_PORT=6000`），
    /// 这时要用 `docker inspect` 读实际值，而不是用模板里的默认值。
    public var webUIPortEnvVar: String? {
        switch self {
        case .napCat: return nil
        case .snowLuma: return "SNOWLUMA_WEBUI_PORT"
        }
    }

    /// 日志里的 WebUI 地址提取规则
    public var webUIKind: WebUIKind? {
        switch self {
        case .napCat: return .napCat
        case .snowLuma: return nil
        }
    }

    /// 补充说明
    public var note: String? {
        switch self {
        case .napCat: return "QQ 机器人容器；WebUI 地址带 token，从容器日志里解析"
        case .snowLuma: return "OneBot 机器人容器；控制台在 5099，noVNC 桌面在 6081"
        }
    }

    /// 解析容器的 WebUI 地址
    ///
    /// 宿主端口由用户在 docker 侧决定（`-p 8080:5099`），所以不能硬编码：
    /// 1. 先看容器**内部**的 WebUI 端口 —— 优先读环境变量（用户可能改了），
    ///    读不到就用模板里的默认值；
    /// 2. 再用实际发布的端口映射，把容器内端口换算成**宿主**端口。
    ///
    /// - Parameters:
    ///   - container: 容器（含实际发布的端口映射）
    ///   - environment: 容器环境变量（`docker inspect` 的结果）
    /// - Returns: WebUI 地址；解析不出来时返回 nil
    public func resolveWebUIURL(
        container: DockerContainer,
        environment: [String: String] = [:]
    ) -> URL? {
        guard let internalPort = resolveInternalWebUIPort(environment: environment),
              let hostPort = container.hostPort(forContainerPort: internalPort)
        else { return nil }
        return URL(string: "http://127.0.0.1:\(hostPort)")
    }

    /// 容器内部的 WebUI 端口
    private func resolveInternalWebUIPort(environment: [String: String]) -> Int? {
        if let envVar = webUIPortEnvVar,
           let raw = environment[envVar],
           let port = Int(raw.trimmingCharacters(in: .whitespaces)),
           port > 0 {
            return port
        }
        return webUIContainerPort
    }

    /// 匹配某个容器
    ///
    /// 先看容器名，再看镜像名 —— 容器名常常是 compose 项目名加服务名
    /// （比如 `napcat-napcat-1`），镜像名反而更稳定。
    public static func match(containerName: String, image: String) -> BuiltinContainer? {
        let name = containerName.lowercased()
        let imageName = image.lowercased()

        for preset in allCases {
            if preset.containerNameHints.contains(where: { name.contains($0) }) {
                return preset
            }
        }
        for preset in allCases {
            if preset.imageHints.contains(where: { imageName.contains($0) }) {
                return preset
            }
        }
        return nil
    }

    /// 某个容器名对应的模板
    public static func preset(forContainer container: DockerContainer) -> BuiltinContainer? {
        match(containerName: container.name, image: container.image)
    }
}
