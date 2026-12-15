# Security Policy

## Reporting Vulnerabilities

If you discover a security vulnerability, please report it privately through this repository's **Security** tab (**Report a vulnerability**) rather than in a public issue. This allows for private discussion and coordinated disclosure.

### What to Include

- Description of the vulnerability
- Steps to reproduce
- Potential impact
- Suggested fix (optional)

### Response Timeline

This is an open source project maintained on a best-effort basis. There are no SLAs. Reports are acknowledged as soon as possible, and confirmed vulnerabilities are worked on.

## Scope

This tool reads local session files from your machine. It does not:
- Make network requests
- Upload or transmit session data
- Require authentication

It runs one external program, `rg` (ripgrep), found on `PATH`, when present.

Security concerns are primarily around:
- Path traversal in file operations
- Information disclosure in error messages
- Shell quoting in the printed `Resume` commands
- Dependency vulnerabilities
