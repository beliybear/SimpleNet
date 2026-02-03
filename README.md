# SimpleNet

A lightweight HTTP client for Swift: declarative requests, async/await, no dependencies.

## Requirements

- iOS 15.0+ / macOS 12.0+
- Swift 5.9+
- Xcode 15.0+

## Installation

### Swift Package Manager

```swift
dependencies: [
    .package(url: "https://github.com/beliybear/SimpleNet.git", from: "1.0.0")
]
```

## Usage

```swift
import SimpleNet

let client = HTTPClient()
let request = HTTPRequest(url: URL(string: "https://api.example.com/users")!, method: .get)
let (data, response) = try await client.data(for: request)
print(response.statusCode)

// JSON body
let req = try HTTPRequest.request(url, method: .post, body: LoginBody(email: "a@b.com", password: "x"))
let res = try await client.perform(req)
let token = try res.decode(TokenResponse.self)
```

## Credits

- [beliybear](https://socprofile.com/beliy.bear/) (Ian Belyakov)

## License

MIT
