import Foundation

/// 一个 Docker 容器
public struct DockerContainer: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let image: String
    /// running / exited / paused / ...
    public let state: String
    /// "Up 2 days" / "Exited (0) 3 hours ago"
    public let status: String
    /// "0.0.0.0:8156->8156/tcp"
    public let ports: String

    public init(id: String, name: String, image: String, state: String, status: String, ports: String) {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.status = status
        self.ports = ports
    }

    public var isRunning: Bool { state.lowercased() == "running" }

    /// 从发布端口映射里找出**宿主端口**
    ///
    /// `docker ps` 的 ports 字段长这样：
    /// `0.0.0.0:5099->5099/tcp, [::]:5099->5099/tcp, 0.0.0.0:3000-3001->3000-3001/tcp`
    ///
    /// 箭头右边是**容器内**端口，左边是**宿主**端口。
    /// 宿主端口由用户在 docker 侧指定（`-p 8080:5099`），
    /// 所以不能拿容器内端口直接当宿主端口用。
    ///
    /// - Parameter containerPort: 容器内的端口
    /// - Returns: 对应的宿主端口；没发布这个端口时返回 nil
    public func hostPort(forContainerPort containerPort: Int) -> Int? {
        for mapping in publishedPorts {
            guard let range = mapping.range(of: "->") else { continue }
            let containerSide = String(mapping[range.upperBound...])
            let hostSide = String(mapping[mapping.startIndex..<range.lowerBound])

            // 容器侧可能是单个端口，也可能是区间 "3000-3001"
            guard let containerPorts = Self.parsePortSpec(containerSide),
                  let containerIndex = containerPorts.firstIndex(of: containerPort) else { continue }

            // 宿主侧同样可能是区间 —— 按**偏移**对应：
            // 宿主 3000-3001 ↔ 容器 3000-3001 时，容器 3001 对应宿主 3001
            guard let hostPorts = Self.parsePortSpec(hostSide), !hostPorts.isEmpty else { continue }
            let hostIndex = min(containerIndex, hostPorts.count - 1)
            return hostPorts[hostIndex]
        }
        return nil
    }

    /// 解析端口描述
    ///
    /// 要能同时吃下这几种写法：
    /// - 容器侧：`5099/tcp`、`3000-3001/tcp`
    /// - 宿主侧：`0.0.0.0:5099`、`[::]:5099`
    static func parsePortSpec(_ spec: String) -> [Int]? {
        // 去掉协议部分："5099/tcp" → "5099"
        var text = spec.split(separator: "/").first.map(String.init) ?? spec
        // 去掉地址部分："0.0.0.0:5099" / "[::]:5099" → "5099"
        if let colon = text.lastIndex(of: ":") {
            text = String(text[text.index(after: colon)...])
        }

        let parts = text.split(separator: "-")
        guard let first = Int(parts[0]) else { return nil }
        if parts.count == 1 { return [first] }
        guard let last = Int(parts[1]), last >= first else { return [first] }
        return Array(first...last)
    }

    /// 逐条拆开 ports 字段（去掉空项）
    private var publishedPorts: [String] {
        ports.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// Docker CLI 的薄封装
public struct DockerCLI: Sendable {
    private let runner: CommandRunner

    public init(runner: CommandRunner = CommandRunner()) {
        self.runner = runner
    }

    /// docker 可执行文件路径
    public func executablePath() -> String? {
        ExecutableLocator.shared.which("docker")
    }

    /// daemon 是否可用
    public func isAvailable() async -> Bool {
        guard let docker = executablePath() else { return false }
        let result = await runner.runIgnoringFailure(docker, arguments: ["info"], timeout: .seconds(10))
        return result.success
    }

    /// 列出所有容器（含已停止的）
    public func listContainers() async throws -> [DockerContainer] {
        guard let docker = executablePath() else {
            throw DockerError.dockerNotFound
        }
        let result = try await runner.run(
            docker,
            arguments: ["ps", "-a", "--format", "json"],
            timeout: .seconds(20)
        )
        guard result.success else {
            throw DockerError.commandFailed("docker ps", result.stderr)
        }
        return Self.parseContainerList(result.stdout)
    }

    /// 读取容器的环境变量
    ///
    /// 有些镜像用环境变量决定内部端口（如 `SNOWLUMA_WEBUI_PORT`），
    /// 用户可以改 —— 只靠镜像的默认值会算错宿主端口。
    public func environment(container name: String) async -> [String: String] {
        guard let docker = executablePath() else { return [:] }
        let result = await runner.runIgnoringFailure(
            docker,
            arguments: ["inspect", "--format", "{{json .Config.Env}}", name],
            timeout: .seconds(15)
        )
        guard result.success,
              let data = result.stdout.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [String]
        else { return [:] }

        var env: [String: String] = [:]
        for entry in list {
            guard let separator = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[entry.startIndex..<separator])
            let value = String(entry[entry.index(after: separator)...])
            env[key] = value
        }
        return env
    }

    /// 启动容器
    public func start(container name: String) async throws {
        try await run(["start", name], action: "启动")
    }

    /// 停止容器
    public func stop(container name: String) async throws {
        try await run(["stop", name], action: "停止")
    }

    /// 重启容器
    public func restart(container name: String) async throws {
        try await run(["restart", name], action: "重启")
    }

    private func run(_ arguments: [String], action: String) async throws {
        guard let docker = executablePath() else {
            throw DockerError.dockerNotFound
        }
        let result = try await runner.run(docker, arguments: arguments, timeout: .seconds(120))
        guard result.success else {
            throw DockerError.commandFailed(action, result.stderr)
        }
    }

    /// 解析 `docker ps --format json` 的逐行 JSON 输出
    static func parseContainerList(_ output: String) -> [DockerContainer] {
        output.split(separator: "\n").compactMap { line in
            guard let data = String(line).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = object["ID"] as? String, !id.isEmpty else {
                return nil
            }
            return DockerContainer(
                id: id,
                name: object["Names"] as? String ?? object["Name"] as? String ?? id,
                image: object["Image"] as? String ?? "",
                state: object["State"] as? String ?? "",
                status: object["Status"] as? String ?? "",
                ports: object["Ports"] as? String ?? ""
            )
        }
    }
}

/// Docker 相关错误
public enum DockerError: Error, LocalizedError {
    case dockerNotFound
    case commandFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .dockerNotFound:
            return "未找到 docker 命令"
        case .commandFailed(let action, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "docker \(action)失败" : "docker \(action)失败：\(detail)"
        }
    }
}
