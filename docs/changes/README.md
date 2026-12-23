# Changes waiting for release

For each change people will see in the app, add one new Markdown file here. Choose a
short, unused name describing the change in lowercase letters, digits and hyphens,
such as `weekly-reset-date.md`. Keep internal tracking numbers out of the name and text.
Leave other entries and the root changelog alone. Skip internal and CLI-only changes.

Write one bullet describing what people will notice. Credit the contributor by name.
For example, `weekly-reset-date.md` could contain the following text.

```markdown
- The weekly allowance now shows the date it resets, even when the reset
  is more than a day away. Thanks to Alex Example.
```

Start the bullet with `- ` and indent wrapped lines by two spaces. Use UTF-8.
Run `make check`. It checks the format and catches repeated entries.
The [release step](../releasing.md) moves these notes into the
[changelog](../../CHANGELOG.md) in filename order and removes the published files.
