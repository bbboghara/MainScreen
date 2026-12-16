# Contributing to Main Screen

Thank you for your interest in Main Screen. This page explains how to report a problem, suggest an idea or send a change.

Main Screen is an independent app based on [Side Screen](https://github.com/tranvuongquocdat/SideScreen). Its original developer does not make or support Main Screen, so please bring questions and problems with Main Screen here, not there.

## Table of Contents

- [Code of Conduct](#code-of-conduct)
- [Ways to Contribute](#ways-to-contribute)
- [Development Setup](#development-setup)
- [Coding Standards](#coding-standards)
- [Pull Request Process](#pull-request-process)
- [Issue Guidelines](#issue-guidelines)

---

## Code of Conduct

Please be respectful and constructive in all interactions. We're building something together, and a positive environment helps everyone contribute their best work.

---

## Ways to Contribute

### Report Bugs

Found a bug? Please open an issue with:
- Clear description of the problem
- Steps to reproduce
- Expected vs actual behavior
- Your environment (macOS version, Android version, device model)
- How the tablet is connected: USB cable, wireless debugging, Wi-Fi or Tailscale

Issues are public. Remove device names, network addresses, pairing codes and anything else private from logs and screenshots first.

### Report a Security Problem

Please don't describe it in a public issue. Open an issue that only says you have found a security problem, and we will agree on a private way to share the details.

### Suggest Features

Have an idea? Open a feature request issue with:
- Description of the feature
- Use case / why it would be helpful
- Any implementation ideas (optional)

### Submit Code

Ready to code? Great! See the development setup below.

### Improve Documentation

Documentation improvements are always welcome:
- Fix typos
- Clarify instructions
- Add examples
- Translate to other languages

### Star the Repository

The simplest way to help - star the repo to help others discover it!

---

## Development Setup

### Prerequisites

**macOS Development:**
- macOS 13 (Ventura) or later
- Swift 5.9 or later, from Xcode or its command line tools. The tests need Xcode
- `adb` for USB mode: `brew install --cask android-platform-tools`

**Android Development:**
- JDK 17
- Android SDK 36, for example from Android Studio

### Clone and Build

```bash
# Clone the repository
git clone https://github.com/bbboghara/MainScreen.git
cd MainScreen

# Build macOS app
cd MacHost
swift build

# Build Android app
cd ../AndroidClient
./gradlew assembleDebug
```

### Run the Tests

```bash
# macOS app, from the top folder (needs Xcode)
cd MacHost && swift test

# Android app, from the top folder
cd AndroidClient && ./gradlew testDebugUnitTest
```

Kotlin code is also checked with [ktlint](https://github.com/pinterest/ktlint) 1.1.1, run in `AndroidClient` as `ktlint "app/src/**/*.kt"`.

### Project Structure

```
MainScreen/
├── MacHost/                 # macOS Swift application
│   ├── Sources/             # Swift source files
│   └── Tests/               # Swift tests
├── AndroidClient/           # Android Kotlin application
│   ├── app/src/main/        # Kotlin source files
│   └── app/src/test/        # Kotlin tests
├── scripts/                 # Build and install scripts
├── resources/               # Assets (logos, screenshots)
└── website/                 # The original Side Screen's website, not used
```

The code still uses the name `SideScreen` for its modules, package names and log folder. Please leave those as they are: changing them would make installed apps lose their settings and permissions.

---

## Coding Standards

### Swift (macOS)

- Follow Swift API Design Guidelines
- Use meaningful variable and function names
- Add documentation comments for public APIs
- Keep functions focused and small

```swift
// Good
func startStreaming() throws {
    // Clear, focused implementation
}

// Avoid
func doStuff() {
    // Vague naming, unclear purpose
}
```

### Kotlin (Android)

- Follow Kotlin coding conventions
- Use Kotlin idioms (null safety, extension functions)
- Prefer immutability (`val` over `var`)
- Use meaningful names

```kotlin
// Good
private fun connectToHost(host: String, port: Int): Result<Connection>

// Avoid
private fun connect(h: String, p: Int): Any?
```

### General Guidelines

- Write self-documenting code
- Add comments only when the "why" isn't obvious
- Keep commits focused and atomic
- Add a test when you fix a bug or change the messages between the two apps
- The two apps can have different versions, so a new message must not break an older app on the other side
- Test your changes before submitting

---

## Pull Request Process

### Before You Start

1. Check existing issues/PRs to avoid duplicate work
2. For major changes, open an issue first to discuss
3. Fork the repository and create a feature branch from `main-screen`, the default branch

### Branch Naming

Use descriptive branch names:
- `feature/tablet-sound`
- `fix/connection-timeout`
- `docs/installation-guide`

### Commit Messages

Write clear, descriptive commit messages:

```
feat: set quality separately for USB and wireless

- Keep a bitrate and frame rate for each connection
- Add both to the Mac app's settings

Closes #42
```

### Submitting

1. Ensure your code builds and its tests pass
2. Test your changes on real devices if possible
3. Update documentation if needed
4. Create a pull request to the `main-screen` branch with:
   - Clear description of changes
   - Link to related issue (if any)
   - Screenshots for UI changes

### License of Contributions

Main Screen is licensed under the [GPL-3.0](LICENSE). By opening a pull request you agree that your contribution is provided under the same license, and that you have the right to provide it.

### Review Process

- Maintainers will review your PR
- Be responsive to feedback
- Make requested changes promptly
- Once approved, your PR will be merged

---

## Issue Guidelines

### Bug Reports

Include:
- **Title**: Brief, descriptive summary
- **Environment**: macOS version, Android version, device models, type of connection
- **Steps to reproduce**: Numbered steps to trigger the bug
- **Expected behavior**: What should happen
- **Actual behavior**: What actually happens
- **Screenshots/logs**: If applicable, without private details. The Mac app's log is at `~/Library/Logs/SideScreen/sidescreen.log`

### Feature Requests

Include:
- **Title**: Brief description of the feature
- **Problem**: What problem does this solve?
- **Solution**: Your proposed solution
- **Alternatives**: Other solutions you considered
- **Additional context**: Mockups, examples, etc.

---

## Questions?

If you have questions about contributing, [open an issue](https://github.com/bbboghara/MainScreen/issues).

Thank you for contributing to Main Screen!
