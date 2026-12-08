import BigInt
@testable import ParaSwift
import XCTest

final class EVMTransactionTests: XCTestCase {
    private func decode(_ json: String) throws -> EVMTransaction {
        try JSONDecoder().decode(EVMTransaction.self, from: Data(json.utf8))
    }

    // MARK: - Decoding (ENG-7902)

    func testDecodesHexQuantities() throws {
        let tx = try decode(#"{"value":"0xde0b6b3a7640000","gasLimit":"5208","nonce":"0x0","chainId":"0x1"}"#)

        XCTAssertEqual(tx.value, BigUInt("1000000000000000000"))
        XCTAssertEqual(tx.gasLimit, 21000)
        XCTAssertEqual(tx.nonce, 0)
        XCTAssertEqual(tx.chainId, 1)
    }

    func testAbsentNullAndEmptyQuantitiesDecodeAsNil() throws {
        let absent = try decode(#"{"to":"0x0000000000000000000000000000000000000001"}"#)
        let empty = try decode(#"{"value":"0x","nonce":"","chainId":null}"#)

        for tx in [absent, empty] {
            XCTAssertNil(tx.value)
            XCTAssertNil(tx.gasLimit)
            XCTAssertNil(tx.nonce)
            XCTAssertNil(tx.chainId)
        }
    }

    func testMalformedQuantitiesFailDecoding() {
        for key in ["value", "gasLimit", "gasPrice", "maxPriorityFeePerGas", "maxFeePerGas", "nonce", "chainId"] {
            for bad in ["0xzz", "zz", "0X1", "0x0x1", "+1", "0x+1", "-1", " 1", "1.5"] {
                XCTAssertThrowsError(try decode(#"{"\#(key)":"\#(bad)"}"#), "\(key)=\(bad)") { error in
                    guard case let DecodingError.dataCorrupted(context) = error else {
                        return XCTFail("Expected dataCorrupted for \(key)=\(bad), got \(error)")
                    }
                    XCTAssertEqual(context.codingPath.last?.stringValue, key)
                }
            }
        }
    }

    // MARK: - MetaMask format (ENG-7901)

    private let sender = "0x19E7E376E7C213B7E7e7e46cc70A5dD086DAff2A"
    private let token = "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
    /// transfer(0x…01, 1)
    private let calldata = "0xa9059cbb00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001"

    func testMetaMaskFormatKeepsCalldata() throws {
        let tx = EVMTransaction(to: token, value: 0, gasLimit: 60000, chainId: 1, data: calldata, type: 2)

        let formatted = try tx.toMetaMaskFormat(from: sender)

        XCTAssertEqual(formatted["data"], calldata)
        XCTAssertEqual(formatted["to"], token)
        XCTAssertEqual(formatted["from"], sender)
        XCTAssertEqual(formatted["value"], "0x0")
        XCTAssertEqual(formatted["gas"], "0xea60")
        XCTAssertEqual(formatted["chainId"], "0x1")
        XCTAssertEqual(formatted["type"], "0x2")
    }

    func testMetaMaskFormatSendsBytecodeForADeployment() throws {
        let tx = EVMTransaction(smartContractByteCode: "0x6080")

        XCTAssertEqual(try tx.toMetaMaskFormat(from: sender)["data"], "0x6080")
    }

    func testMetaMaskFormatOmitsDataForAPlainTransfer() throws {
        let tx = EVMTransaction(to: token, value: 1, gasLimit: 21000)

        XCTAssertNil(try tx.toMetaMaskFormat(from: sender)["data"])
    }

    func testMetaMaskFormatRejectsContractFieldsItCannotEncode() {
        let transactions = [
            EVMTransaction(contract: token, abi: "[]", function: "transfer", args: ["0x1", "1"], gasLimit: 60000),
            EVMTransaction(to: token, smartContractAbi: "[]"),
            EVMTransaction(to: token, smartContractFunctionName: "transfer"),
            EVMTransaction(to: token, smartContractFunctionArgs: ["1"]),
            EVMTransaction(to: token, smartContractAbi: "[]", smartContractFunctionName: "transfer", data: calldata),
            EVMTransaction(to: token, data: calldata, accessList: [EVMAccessListEntry(address: token, storageKeys: [])], type: 1),
        ]
        for tx in transactions {
            XCTAssertThrowsError(try tx.toMetaMaskFormat(from: sender))
        }
    }

    func testMetaMaskFormatAcceptsAnEmptyAccessList() throws {
        let tx = EVMTransaction(to: token, data: calldata, accessList: [], type: 2)

        XCTAssertEqual(try tx.toMetaMaskFormat(from: sender)["data"], calldata)
    }
}
