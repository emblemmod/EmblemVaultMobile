# Security

## Scope

Emblem Vault Mobile is a beta, local-first application. It has not received an independent security audit, and no security guarantee is implied by this repository.

Please do not use real passwords, recovery codes, private documents, release keys, or production data when creating bug reports or reproductions.

## Reporting a vulnerability

Please do not disclose an unpatched vulnerability in a public issue. Use GitHub's private vulnerability reporting or contact the repository maintainer through the contact method listed on the maintainer's GitHub profile.

Include:

- A short description of the issue.
- Affected platform and version.
- Reproduction steps that use only synthetic data.
- The potential impact.
- Any suggested mitigation.

Allow time for the issue to be investigated and fixed before public disclosure.

## AI-assisted development

AI coding assistance was used during development. It does not constitute a security audit, formal verification, or expert review. Please evaluate security-sensitive changes independently and report suspected vulnerabilities through a private channel rather than assuming that automated tests or AI-assisted review establish safety.

## Release and signing material

Release keystores, `android/key.properties`, `android/local.properties`, passwords, recovery codes, and exported vault files must remain outside source control. If any of these are accidentally exposed, revoke or replace the affected material immediately.
