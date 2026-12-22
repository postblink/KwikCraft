# Recipe source catalog provenance

`RecipeSources.lua` is a compact, generated subset of the installed What's Training?
11.4.8 `Crafting/Recipes/Camelot/*.lua` records. It retains recipe spell ID, skill
requirement, output and teaching-item IDs, source categories and the recorded bound
flag. It intentionally omits detailed faction, reputation, quest and vendor-location
requirements. No reference entry establishes that the requirements are met.

Learn can also read the optional, separately installed What's Training? Recipe
Sources data pack (tested with 12.0.0 Camelot) on demand. It joins by recipe
spell ID, not output or teaching-item ID. Names, example places, faction hints,
quest alternatives and drop groups are read only for hover. This is a data-table
integration, not a stable API. Missing details fall back to the bundled catalog
and personal trainer visits. The optional pack is not bundled or used in pricing.

The source addon identifies its author as Sveng and includes the MIT license reproduced
in `LICENSE-WhatsTraining.txt`. That license describes the addon; the underlying game
and source-data provenance have not been independently audited. Records are reference
data, not evidence of current availability, auctionability or character eligibility.

Source file SHA-256 hashes from the installed 11.4.8 copy are in
`tools/WhatsTraining-11.4.8.sha256`; its repository revision and the exact data-client
build were not available in the installed artifact. The catalog generator is
`tools/generate_recipe_sources.lua`. Invoke it against an independently obtained matching
source tree and compare the generated file twice before replacing it.

The catalog is intended only for WoW Forever interface 16001 and is currently keyed by
English profession names. A missing name or source is not evidence that a recipe or
source does not exist. Trainer observations and AH scan observations remain separate.
