# Repo workflow

One feature per branch. The branch contains one logical change, pushed to
upstream before it is deleted. Never bundle unrelated features.

## Rules

1. Start from the current stable base, normally `upstream/main` or the last
   reviewed branch tip.
2. Name the branch `feature/<short-name>`, `fix/<short-name>`, or
   `docs/<short-name>`.
3. Write the test first, then the implementation. Keep commits atomic.
4. Run the relevant test suite before pushing.
5. Push the branch to upstream. Do not merge into `upstream/main` without
   explicit approval.
6. After the branch is pushed and handed off, delete the local copy. Delete a
   remote branch only after explicit approval.
7. Never switch branches or delete a branch while a background job depends on
   scripts in that branch's working tree.

## Current exception

The three task features were originally bundled on `feature/ftp-nat-lab` and
pushed together. The full measurement job is still running from that working
tree, so the branch stays checked out until the job finishes. Final results
will go on their own branch, then be pushed and cleaned up.

Future work follows the one-branch-per-feature rule above.
