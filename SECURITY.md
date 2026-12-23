# Security policy

## Supported versions

Only the [latest release](https://github.com/Paarth2006/Walldrift/releases/latest) gets security fixes. Walldrift doesn't update itself, so check that page now and then.

## Report a vulnerability

Please don't open a public issue. [Report it privately on GitHub](https://github.com/Paarth2006/Walldrift/security/advisories/new) instead. Only you and I can see the report, and we can talk about it there.

If that doesn't work, email me at the address on [my GitHub profile](https://github.com/Paarth2006), which you can see when you're signed in to GitHub.

It helps to include:

- your Walldrift and macOS versions
- what someone could do with the problem
- the steps to reproduce it, on a test Mac or virtual machine if they change files

I look after Walldrift alone in my spare time, so I can't promise a response time. Please give me a chance to release a fix before you share the details. I'm happy to credit you.

## What matters most

Walldrift runs as you, outside the macOS sandbox, and never asks for an administrator password. I especially want to hear about ways to make it:

- write or replace files other than your wallpaper settings and its own files
- stop a process other than your own `WallpaperAgent`
- lose or silently replace the backup of your wallpaper settings
- reveal your location, including through **Copy Debug Info**

## Already known

- The app isn't notarized by Apple, so macOS blocks it the first time you open it. Download it only from this repository's releases.
- The backup's checksum catches damage and accidental edits. It can't stop software that can already change files in your account.

If something just isn't working, please open a [normal issue](https://github.com/Paarth2006/Walldrift/issues/new/choose) instead.
