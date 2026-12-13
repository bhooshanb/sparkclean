import Foundation

/// Dodo Payments' public license endpoints. They take no API key, so the app
/// calls them directly and carries no secret.
/// https://docs.dodopayments.com/api-reference/licenses/activate-license
struct DodoLicenseClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let sparkCleanProductID = "pdt_0Nprlffo5loQH8LXIUrpw"

    var baseURL = URL(string: "https://live.dodopayments.com")!
    /// SparkClean's product IDs. Dodo accepts any merchant's key, so without
    /// these a key bought for another product would activate too.
    var productIDs: Set<String> = [DodoLicenseClient.sparkCleanProductID]
    var transport: Transport = { try await URLSession.shared.data(for: $0) }

    /// Returns the ID of this Mac's activation.
    func activate(licenseKey: String, deviceName: String) async throws -> String {
        let (data, status) = try await post(
            "licenses/activate", ["license_key": licenseKey, "name": deviceName])
        switch status {
        case 200, 201: break
        case 403: throw failure("This license key is no longer active.")
        case 404: throw failure("This license key was not found. Check it and try again.")
        case 422: throw failure("This license key has reached its activation limit.")
        default: throw failure("License service returned an error (\(status)).")
        }
        let response = try JSONDecoder().decode(Activation.self, from: data)
        if !productIDs.isEmpty, !productIDs.contains(response.product?.product_id ?? "") {
            // Give the activation back before refusing it.
            try? await deactivate(licenseKey: licenseKey, instanceID: response.id)
            throw failure("This license key is for a different product.")
        }
        return response.id
    }

    func validate(licenseKey: String, instanceID: String) async throws -> Bool {
        let (data, status) = try await post(
            "licenses/validate",
            ["license_key": licenseKey, "license_key_instance_id": instanceID])
        guard status == 200 else { throw failure("License service returned an error (\(status)).") }
        return try JSONDecoder().decode(Validation.self, from: data).valid
    }

    private func deactivate(licenseKey: String, instanceID: String) async throws {
        _ = try await post(
            "licenses/deactivate",
            ["license_key": licenseKey, "license_key_instance_id": instanceID])
    }

    private func post(_ path: String, _ body: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 20
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw failure("The license service returned an invalid response.")
        }
        return (data, http.statusCode)
    }

    private func failure(_ message: String) -> SparkCleanLicenseError {
        .verificationFailed(message)
    }

    private struct Activation: Decodable {
        let id: String
        let product: Product?
        struct Product: Decodable { let product_id: String }
    }

    private struct Validation: Decodable { let valid: Bool }
}
