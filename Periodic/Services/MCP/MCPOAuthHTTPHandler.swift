import Foundation

struct MCPOAuthHTTPHandler: Sendable {
    private let service: MCPOAuthService

    init(service: MCPOAuthService) {
        self.service = service
    }

    func handles(path: String) -> Bool {
        let route = routePath(path)
        return route.hasPrefix("/.well-known/")
            || route.hasPrefix("/oauth/")
    }

    func response(
        method: String,
        path: String,
        headers: [String: String],
        body: Data,
        origin: String
    ) async -> MCPProtocolResponse {
        let route = routePath(path)
        do {
            switch (method, route) {
            case ("GET", "/.well-known/oauth-protected-resource"),
                 ("GET", "/.well-known/oauth-protected-resource/mcp"):
                return jsonResponse([
                    "resource": "\(origin)/mcp",
                    "authorization_servers": [origin],
                    "scopes_supported": MCPPermission.allCases.map(\.rawValue),
                    "bearer_methods_supported": ["header"],
                    "resource_name": "Periodic"
                ])

            case ("GET", "/.well-known/oauth-authorization-server"):
                return jsonResponse([
                    "issuer": origin,
                    "authorization_endpoint": "\(origin)/oauth/authorize",
                    "token_endpoint": "\(origin)/oauth/token",
                    "registration_endpoint": "\(origin)/oauth/register",
                    "response_types_supported": ["code"],
                    "grant_types_supported": ["authorization_code"],
                    "code_challenge_methods_supported": ["S256"],
                    "token_endpoint_auth_methods_supported": ["none"],
                    "scopes_supported": MCPPermission.allCases.map(\.rawValue),
                    "authorization_response_iss_parameter_supported": true
                ])

            case ("POST", "/oauth/register"):
                return try await registerClient(
                    body: body,
                    contentType: headers["content-type"]
                )

            case ("GET", "/oauth/authorize"):
                return try await beginAuthorization(path: path, origin: origin)

            case ("GET", "/oauth/authorize/status"):
                return await authorizationStatus(path: path)

            case ("POST", "/oauth/token"):
                return try await exchangeToken(
                    body: body,
                    contentType: headers["content-type"]
                )

            default:
                return MCPProtocolResponse(
                    status: 405,
                    headers: ["Allow": allowedMethods(for: route)]
                )
            }
        } catch let error as MCPOAuthError {
            return oauthErrorResponse(error)
        } catch {
            return oauthErrorResponse(.invalidRequest("Periodic 无法处理 OAuth 请求。"))
        }
    }

    private func registerClient(
        body: Data,
        contentType: String?
    ) async throws -> MCPProtocolResponse {
        guard contentType?.lowercased().hasPrefix("application/json") == true,
              let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw MCPOAuthError.invalidRequest("OAuth 注册请求必须是 JSON 对象。")
        }
        let registration = try await service.registerClient(
            clientName: object["client_name"] as? String ?? "MCP 客户端",
            redirectURIs: object["redirect_uris"] as? [String] ?? [],
            grantTypes: object["grant_types"] as? [String] ?? [],
            responseTypes: object["response_types"] as? [String] ?? [],
            tokenEndpointAuthMethod: object["token_endpoint_auth_method"] as? String ?? "none",
            applicationType: object["application_type"] as? String
        )
        var response: [String: Any] = [
            "client_id": registration.id,
            "client_id_issued_at": Int(registration.createdAt.timeIntervalSince1970),
            "client_name": registration.clientName,
            "redirect_uris": registration.redirectURIs,
            "grant_types": registration.grantTypes,
            "response_types": registration.responseTypes,
            "token_endpoint_auth_method": registration.tokenEndpointAuthMethod
        ]
        if let applicationType = registration.applicationType {
            response["application_type"] = applicationType
        }
        return jsonResponse(response, status: 201)
    }

    private func beginAuthorization(
        path: String,
        origin: String
    ) async throws -> MCPProtocolResponse {
        let query = queryItems(path)
        guard query["response_type"] == "code",
              let clientID = query["client_id"],
              let redirectURI = query["redirect_uri"],
              let codeChallenge = query["code_challenge"],
              let resource = query["resource"] else {
            throw MCPOAuthError.invalidRequest("OAuth 授权请求缺少必要参数。")
        }
        let request = try await service.beginAuthorization(
            clientID: clientID,
            redirectURI: redirectURI,
            codeChallenge: codeChallenge,
            codeChallengeMethod: query["code_challenge_method"] ?? "",
            scope: query["scope"],
            state: query["state"],
            resource: resource,
            expectedResource: "\(origin)/mcp"
        )
        let escapedClientName = htmlEscaped(request.clientName)
        let requestID = request.id.uuidString
        let html = """
        <!doctype html>
        <html lang="zh-Hans">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>连接 Periodic</title>
          <style>
            :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, sans-serif; }
            body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: Canvas; color: CanvasText; }
            main { width: min(520px, calc(100vw - 48px)); padding: 28px; border: 1px solid color-mix(in srgb, CanvasText 15%, transparent); border-radius: 16px; }
            h1 { margin-top: 0; font-size: 24px; }
            p { line-height: 1.55; color: color-mix(in srgb, CanvasText 70%, transparent); }
            .status { margin-top: 20px; font-weight: 600; color: CanvasText; }
          </style>
        </head>
        <body>
          <main>
            <h1>在 Periodic 中确认连接</h1>
            <p><strong>\(escapedClientName)</strong> 正在请求访问本机 Periodic MCP 服务。</p>
            <p>请切换到 Periodic 查看权限范围并批准或拒绝。此页面会在确认后自动返回客户端。</p>
            <p class="status" id="status">正在等待确认…</p>
          </main>
          <script>
            const status = document.getElementById("status");
            async function poll() {
              try {
                const response = await fetch("/oauth/authorize/status?id=\(requestID)", { cache: "no-store" });
                const value = await response.json();
                if (value.status === "redirect" && value.redirect) {
                  window.location.replace(value.redirect);
                  return;
                }
                if (value.status === "expired") {
                  status.textContent = "授权请求已过期，请返回客户端重试。";
                  return;
                }
              } catch (_) {
                status.textContent = "暂时无法读取确认状态，正在重试…";
              }
              setTimeout(poll, 750);
            }
            poll();
          </script>
        </body>
        </html>
        """
        return MCPProtocolResponse(
            status: 200,
            body: Data(html.utf8),
            headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Content-Security-Policy":
                    "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'"
            ]
        )
    }

    private func authorizationStatus(path: String) async -> MCPProtocolResponse {
        guard let rawID = queryItems(path)["id"],
              let requestID = UUID(uuidString: rawID) else {
            return jsonResponse(["status": "expired"], status: 404)
        }
        switch await service.status(requestID: requestID) {
        case .pending:
            return jsonResponse(["status": "pending"])
        case .redirect(let redirect) where !redirect.isEmpty:
            return jsonResponse(["status": "redirect", "redirect": redirect])
        case .redirect:
            return jsonResponse(["status": "expired"], status: 404)
        }
    }

    private func exchangeToken(
        body: Data,
        contentType: String?
    ) async throws -> MCPProtocolResponse {
        guard contentType?.lowercased().hasPrefix("application/x-www-form-urlencoded") == true,
              let formText = String(data: body, encoding: .utf8) else {
            throw MCPOAuthError.invalidRequest("OAuth token 请求必须使用表单编码。")
        }
        let form = formItems(formText)
        guard form["grant_type"] == "authorization_code",
              let code = form["code"],
              let clientID = form["client_id"],
              let redirectURI = form["redirect_uri"],
              let codeVerifier = form["code_verifier"] else {
            throw MCPOAuthError.unsupportedGrantType
        }
        let token = try await service.exchangeAuthorizationCode(
            code: code,
            clientID: clientID,
            redirectURI: redirectURI,
            codeVerifier: codeVerifier
        )
        return jsonResponse(
            [
                "access_token": token.accessToken,
                "token_type": "Bearer",
                "scope": token.scope
            ],
            extraHeaders: ["Pragma": "no-cache"]
        )
    }

    private func oauthErrorResponse(_ error: MCPOAuthError) -> MCPProtocolResponse {
        let code: String
        let status: Int
        switch error {
        case .invalidClient:
            code = "invalid_client"
            status = 401
        case .invalidGrant, .authorizationExpired:
            code = "invalid_grant"
            status = 400
        case .unsupportedGrantType:
            code = "unsupported_grant_type"
            status = 400
        case .invalidScope:
            code = "invalid_scope"
            status = 400
        case .invalidRequest, .invalidRedirectURI:
            code = "invalid_request"
            status = 400
        }
        return jsonResponse(
            [
                "error": code,
                "error_description": error.localizedDescription
            ],
            status: status
        )
    }

    private func jsonResponse(
        _ object: [String: Any],
        status: Int = 200,
        extraHeaders: [String: String] = [:]
    ) -> MCPProtocolResponse {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        var headers = extraHeaders
        headers["Content-Type"] = "application/json; charset=utf-8"
        return MCPProtocolResponse(status: status, body: data, headers: headers)
    }

    private func routePath(_ path: String) -> String {
        path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
    }

    private func queryItems(_ path: String) -> [String: String] {
        let normalizedPath = path.replacingOccurrences(of: "+", with: "%20")
        guard let components = URLComponents(string: "http://localhost\(normalizedPath)") else {
            return [:]
        }
        return Dictionary(
            components.queryItems?.compactMap { item in
                item.value.map { (item.name, $0) }
            } ?? [],
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func formItems(_ value: String) -> [String: String] {
        queryItems("/?\(value)")
    }

    private func allowedMethods(for route: String) -> String {
        switch route {
        case "/oauth/register", "/oauth/token":
            "POST"
        default:
            "GET"
        }
    }

    private func htmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
