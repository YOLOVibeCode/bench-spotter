# brain

The answering service for the Mac, and the desk client to try it with no phone and no glasses.
Node 26, TypeScript run directly, no dependencies.

```
npm start            start the brain (settings in ~/.config/bench-spotter/brain.json)
npm run pair         put the pairing link for the app on the clipboard
npm run ask          the desk client: type what you would say
npm run fake -- --port 8791 --token <test token>     the fake brain, for tests
npm test             the tests; none of them uses Claude
npm run check:live   by hand: the three kinds of help with the real Claude Code, on made-up notes
```

Everything else is in [docs/brain.md](../docs/brain.md).
