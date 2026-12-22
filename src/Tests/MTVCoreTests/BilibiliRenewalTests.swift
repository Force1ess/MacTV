import Foundation
import Testing
@testable import MTVCore

private class RenewalTransport: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let url = request.url!
    var body = ""
    var headers = [String:String]()
    if url.lastPathComponent == "info" {
      body = #"{"code":0,"data":{"refresh":true,"timestamp":1700000000000}}"#
    } else if url.host == "www.bilibili.com", url.lastPathComponent.count == 256 {
      body = #"<div id="1-name">challenge</div>"#
    } else if url.path.hasSuffix("/cookie/refresh") {
      headers["Set-Cookie"] = "SESSDATA=new; Domain=.bilibili.com; Path=/; Secure, bili_jct=newcsrf; Domain=.bilibili.com; Path=/; Secure"
      body = #"{"code":0,"data":{"refresh_token":"next-token"}}"#
    } else if url.path.hasSuffix("/confirm/refresh"), request.value(forHTTPHeaderField:"Cookie")?.contains("SESSDATA=new") == true {
      body = #"{"code":0}"#
    }
    let response = HTTPURLResponse(url:url,statusCode:body.isEmpty ? 400 : 200,httpVersion:nil,headerFields:headers)!
    client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
    client?.urlProtocol(self,didLoad:Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}

struct BilibiliRenewalTests {
  @Test func rotatesAndConfirmsWithNewSession() async throws {
    let store = PluginSessionStore(service:"test.renewal." + UUID().uuidString)
    var initial = PluginSession(pluginID:"mtv.bilibili",domains:["api.bilibili.com"],cookie:"SESSDATA=old; bili_jct=oldcsrf")
    initial.refreshToken = "old-token"
    try store.save(initial)
    defer { try? store.remove(pluginID: initial.pluginID) }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RenewalTransport.self]
    try await BilibiliSessionRenewal.renew(initial, store:store, configuration:config)
    let saved = try #require(try store.load(pluginID: initial.pluginID))
    #expect(saved.refreshToken == "next-token")
    #expect(saved.cookie.contains("SESSDATA=new"))
    #expect(saved.pendingConfirmation == nil)
    #expect(saved.authIdentity == initial.authIdentity)
  }
}
