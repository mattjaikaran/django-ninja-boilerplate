# Pull Request

## Description

<!-- Provide a clear and concise description of what this PR does. -->
<!-- Include the motivation and context for the changes. -->

### What changed?


### Why was this change needed?


## Delivery

<!-- One wave and one size per PR. See CONTRIBUTING.md and docs/product/journeys.md. -->

- Closes #
- Wave: W1 backend / W2 frontend / W3 Playwright / W4 optional apps and scale
- Size: S / M / L
- Batch issues: (list the issues this PR closes together, or n/a)
- Spec or ticket: S-NNN in `tasks/specs/` or T-NNN in `docs/tickets/` (or n/a)

## Type of Change

<!-- Mark the relevant option with an "x" -->

- [ ] **Feature** - New functionality or capability
- [ ] **Bug Fix** - Fixes an issue without changing existing functionality
- [ ] **Refactor** - Code changes that neither fix a bug nor add a feature
- [ ] **Performance** - Improves performance without changing functionality
- [ ] **Documentation** - Updates to documentation only
- [ ] **Tests** - Adding or updating tests only
- [ ] **CI/CD** - Changes to CI/CD configuration
- [ ] **Dependencies** - Dependency updates or changes
- [ ] **Breaking Change** - Changes that break backward compatibility

## Related Issues

<!-- Link any related issues using GitHub keywords -->
<!-- Examples: "Fixes #123", "Closes #456", "Related to #789" -->

-

## Testing Done

<!-- Describe the testing you have performed -->
<!-- Include relevant details about your test environment -->

### Test Commands Run

```bash
# Example:
# just test
# just lint
```

### Tests

<!-- See the testing policy in AGENTS.md. Features are verified by Playwright journeys. -->

- [ ] All existing tests pass
- [ ] New tests cover only smoke, permission, contract, or a real-bug regression
- [ ] At most one new test file

### Manual Testing

<!-- Describe any manual testing performed -->


## Screenshots / Recordings

<!-- If this PR includes UI changes, add screenshots or recordings -->
<!-- Delete this section if not applicable -->

| Before | After |
|--------|-------|
|        |       |

## API Changes

<!-- If this PR changes the API, document the changes -->
<!-- Delete this section if not applicable -->

### New Endpoints


### Modified Endpoints


### Removed Endpoints


## Database Changes

<!-- If this PR includes database migrations -->
<!-- Delete this section if not applicable -->

- [ ] New migrations included
- [ ] Migrations are reversible
- [ ] Data migration tested (if applicable)

## Checklist

<!-- Ensure all items are completed before requesting review -->

### Code Quality
- [ ] Code follows the project's style guidelines (ruff, pre-commit)
- [ ] Self-review of code completed
- [ ] Code is well-commented, especially in complex areas
- [ ] No unnecessary debugging code or print statements

### Testing
- [ ] Tests pass locally (`just test`)
- [ ] Linting passes (`just lint`)
- [ ] Gauntlet passes (`just gauntlet-quick`)
- [ ] Type checking passes (if applicable)

### Documentation
- [ ] Documentation updated (if needed)
- [ ] API documentation updated (if API changes)
- [ ] CHANGELOG updated (for significant changes)

### Security
- [ ] No sensitive data (secrets, credentials) committed
- [ ] Security implications considered
- [ ] Input validation added where needed

### Deployment
- [ ] Environment variables documented (if new ones added)
- [ ] Migration steps documented (if needed)
- [ ] Backward compatible (or breaking changes documented)

## Additional Notes

<!-- Any additional information reviewers should know -->


---

<!--
Review order:
1. CI or the local gate passes.
2. matt-reviewer reviews first and posts findings.
3. The owner approves.
A PR merges only with both approvals on its current head commit. Rebase,
never merge main, so the approvals stay valid.

Reviewer guidelines:
- Check code quality and adherence to project standards
- Verify the change is smoke, contract or a real-bug regression test
- Review for security implications
- Ensure documentation and the OpenAPI contract are updated
- Test locally if possible
-->

## Model

<!-- The model or models that did the work, comma separated, e.g. `anthropic/claude-opus-5-5`. Write `none (by hand)` when no model helped. Never `unknown`: the factory fills this in for you. -->

## Screenshots

<!-- A PR that changes UI files (pages, components, styles) needs screenshots. Run `agent-run pr-shots <PR#>` (config: .github/pr-screenshots.json) or link your own images with `?raw=true` from the `agent-screenshots` branch. Never commit images to the PR. No UI file changed: delete this section. -->
