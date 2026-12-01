import XCTest
@testable import AiServiceHubCore

/// 内置容器模板
final class BuiltinContainerTests: XCTestCase {

    /// 按容器名匹配（compose 项目名 + 服务名的形式）
    func testMatchesByContainerName() {
        XCTAssertEqual(
            BuiltinContainer.match(containerName: "napcat-napcat-1", image: "mlikiowa/napcat-docker:latest"),
            .napCat
        )
        XCTAssertEqual(
            BuiltinContainer.match(containerName: "snowluma", image: "motricseven7/snowluma:latest"),
            .snowLuma
        )
    }

    /// 按镜像名匹配（容器名被改过时的兜底）
    func testMatchesByImage() {
        XCTAssertEqual(
            BuiltinContainer.match(containerName: "my-bot", image: "motricseven7/snowluma:latest"),
            .snowLuma
        )
    }

    /// 大小写不敏感
    func testMatchIsCaseInsensitive() {
        XCTAssertEqual(
            BuiltinContainer.match(containerName: "SnowLuma", image: ""),
            .snowLuma
        )
    }

    /// 不认识的容器返回 nil
    func testUnknownContainerHasNoMatch() {
        XCTAssertNil(
            BuiltinContainer.match(containerName: "postgres", image: "postgres:16")
        )
    }

    /// SnowLuma 的 WebUI 端口是**容器内**的端口，宿主端口运行时才知道
    func testSnowLumaDeclaresContainerPort() {
        XCTAssertEqual(BuiltinContainer.snowLuma.webUIContainerPort, 5099)
        XCTAssertEqual(BuiltinContainer.snowLuma.webUIPortEnvVar, "SNOWLUMA_WEBUI_PORT")
        // 它不在日志里打印地址，所以没有提取规则
        XCTAssertNil(BuiltinContainer.snowLuma.webUIKind)
    }

    /// NapCat 的地址带 token，只能从日志里解析
    func testNapCatReliesOnLogParsing() {
        XCTAssertNil(BuiltinContainer.napCat.webUIContainerPort)
        XCTAssertEqual(BuiltinContainer.napCat.webUIKind, .napCat)
    }

    /// 模板标识不重复
    func testIdentifiersAreUnique() {
        let identifiers = BuiltinContainer.allCases.map(\.identifier)
        XCTAssertEqual(Set(identifiers).count, identifiers.count)
    }

    /// 通过 DockerContainer 匹配
    func testMatchThroughDockerContainer() {
        let container = DockerContainer(
            id: "abc",
            name: "snowluma",
            image: "motricseven7/snowluma:latest",
            state: "running",
            status: "Up 2 hours",
            ports: "0.0.0.0:5099->5099/tcp"
        )
        XCTAssertEqual(BuiltinContainer.preset(forContainer: container), .snowLuma)
    }
}

/// 端口映射解析
final class DockerPortMappingTests: XCTestCase {

    private func container(ports: String) -> DockerContainer {
        DockerContainer(
            id: "abc",
            name: "snowluma",
            image: "motricseven7/snowluma:latest",
            state: "running",
            status: "Up 2 hours",
            ports: ports
        )
    }

    /// 标准映射：宿主端口与容器端口相同
    func testHostPortSameAsContainerPort() {
        let c = container(ports: "0.0.0.0:5099->5099/tcp")
        XCTAssertEqual(c.hostPort(forContainerPort: 5099), 5099)
    }

    /// 用户改了宿主端口：`-p 8080:5099`
    func testHostPortDiffersFromContainerPort() {
        let c = container(ports: "0.0.0.0:8080->5099/tcp")
        XCTAssertEqual(c.hostPort(forContainerPort: 5099), 8080)
    }

    /// IPv6 映射也在列表里
    func testIgnoresIPv6Mapping() {
        let c = container(ports: "0.0.0.0:8080->5099/tcp, [::]:8080->5099/tcp")
        XCTAssertEqual(c.hostPort(forContainerPort: 5099), 8080)
    }

    /// 端口区间
    func testHandlesPortRange() {
        let c = container(ports: "0.0.0.0:3000-3001->3000-3001/tcp, 0.0.0.0:5099->5099/tcp")
        XCTAssertEqual(c.hostPort(forContainerPort: 3000), 3000)
        XCTAssertEqual(c.hostPort(forContainerPort: 3001), 3001)
        XCTAssertEqual(c.hostPort(forContainerPort: 5099), 5099)
    }

    /// 没有发布这个端口
    func testUnpublishedPortReturnsNil() {
        let c = container(ports: "0.0.0.0:3000-3001->3000-3001/tcp")
        XCTAssertNil(c.hostPort(forContainerPort: 5099))
    }

    /// 完整解析：SnowLuma
    func testResolvesSnowLumaWebUIURL() {
        let c = container(ports: "0.0.0.0:5099->5099/tcp, [::]:5099->5099/tcp, 0.0.0.0:6081->6081/tcp")
        let url = BuiltinContainer.snowLuma.resolveWebUIURL(container: c)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:5099")
    }

    /// 用户改了宿主端口后，地址跟着变
    func testResolvesRemappedWebUIURL() {
        let c = container(ports: "0.0.0.0:18080->5099/tcp")
        let url = BuiltinContainer.snowLuma.resolveWebUIURL(container: c)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:18080")
    }

    /// 用户改了容器内部端口（环境变量），也要跟上
    func testRespectsEnvironmentPortOverride() {
        let c = container(ports: "0.0.0.0:7000->7000/tcp")
        let env = ["SNOWLUMA_WEBUI_PORT": "7000"]
        let url = BuiltinContainer.snowLuma.resolveWebUIURL(container: c, environment: env)
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:7000")
    }

    /// 环境变量里的端口没发布时解析不出来
    func testUnpublishedEnvironmentPortReturnsNil() {
        let c = container(ports: "0.0.0.0:5099->5099/tcp")
        let env = ["SNOWLUMA_WEBUI_PORT": "7000"]
        XCTAssertNil(BuiltinContainer.snowLuma.resolveWebUIURL(container: c, environment: env))
    }

    /// NapCat 没有固定端口（地址带 token，从日志解析）
    func testNapCatHasNoFixedWebUIURL() {
        let c = container(ports: "0.0.0.0:6099->6099/tcp")
        XCTAssertNil(BuiltinContainer.napCat.resolveWebUIURL(container: c))
    }
}
