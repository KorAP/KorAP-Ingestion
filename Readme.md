## KorAP Ingestion

Converts TEI XML files to KorAP XML, annotates them with TreeTagger, Marmot, Malt, Spacy, CoreNLP, OpenNLP, indexes them and starts a KorAP instance.

## Usage (TEI I5)

By default, place your `.i5.xml` files in the `I5` directory in the root of the project:

```bash
make
```

Alternatively, you can specify a different source directory containing your `.i5.xml` files using the `SRC_DIR` variable:

```bash
make SRC_DIR=/path/to/your/files
```

Then open http://localhost:64543 in your browser.

If port `64543` is already in use on your host (e.g. by another process or IDE port-forwarding helper), you can specify a different host port using the `KORAP_PORT` variable:

```bash
make KORAP_PORT=64544
```

Then open the corresponding URL (e.g., http://localhost:64544) in your browser.

### Index format

The index is built with the Krill indexer of the Kustvakt image that
[KorAP-Docker](https://github.com/KorAP/KorAP-Docker) runs, so that KorAP can
use it (Kustvakt 2 cannot use the indexes of Kustvakt 1.x and vice versa).
Set `KUSTVAKT_IMAGE` to index for another Kustvakt image. An index in `target/`
for another Kustvakt, e.g. one built before KorAP-Docker moved to Kustvakt 2,
is moved aside to `target/index.<date>` and rebuilt from the Krill tars in
`build/`; without them, it is upgraded with the index upgrade tool of Krill.

### Describing your corpus in the user interface

The KorAP UI has a *Corpus* entry in its documentation menu that shows a
placeholder page until you describe the corpus you are serving. To fill it,
put a `doc/corpus.html.ep` template into the `custom` directory:

```bash
mkdir -p custom/doc
$EDITOR custom/doc/corpus.html.ep
make korap
```

Such a template is mostly HTML, with `<%= ... %>` for embedded Perl; a file
ending in `.html.md` is rendered as Markdown instead. KorAP-Docker's
[custom/README.md](https://github.com/KorAP/KorAP-Docker/blob/master/custom/README.md)
lists the templates you can provide -- including a references page stating how
your corpus should be cited -- and ships commented examples.

Use `KALAMAR_TEMPLATES` to keep those templates elsewhere:

```bash
make korap KALAMAR_TEMPLATES=my-corpus-docs
```

### Testing a Kalamar instance's customizations

By default the KorAP UI comes up as stock Kalamar. To test the config and
templates of a separate `Kalamar-Instance-*` checkout (e.g. the IDS instance,
with its custom corpus/doc pages, navigation and localization), point
`KALAMAR_INSTANCE` at that checkout:

```bash
make korap KALAMAR_INSTANCE=../Kalamar-Instance-IDS
```

The instance ships a `compose.instance.yaml` describing which of its files are
mounted where in the `kalamar` container, so this project needs no knowledge of
any particular instance and the instance can be kept up to date independently
(`git pull` in its checkout). Combine with `KORAP_PORT` as usual.

### Standard TEI P5 Support

Standard TEI P5 files (which typically contain one text per file) can be batch-converted together. By default, place your `.xml` files in the `TEI` directory in the root of the project:

```bash
make
```

All files in the `TEI` directory will be packaged into a single KorAP-XML zip archive.

You can specify a different source directory using the `TEI_DIR` variable:

```bash
make TEI_DIR=/path/to/your/tei/files
```

By default, texts are assigned automatic three-part KorAP/DeReKo sigles starting from:
```
--auto-textsigle 'TEI/XYZ.00001'
```
You can customize this or define a mapping from the `xml:id` of each text to a sigle. For example, if your XML files have IDs like this:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<TEI xmlns="http://www.tei-c.org/ns/1.0" xml:id="SK.UL.1981.1" version="3.4.0">
  <teiHeader>
```

You can extract the three-part sigle (e.g., `SK/UL/19811`) by overriding the `TEI_FLAGS` variable with a matching regular expression:

```bash
make TEI_FLAGS='--xmlid-to-textsigle '\''([A-Z]+)\.(.*)\.([0-9]+)\.*([0-9])@$$1/$$2/$$3$$4'\'''
```

### Using Inline Annotations

If your source XML files already contain tokenization, sentence boundaries, and inline annotations that you want to use directly, you can set the `USE_INLINE_ANNOTATIONS_AS` variable to the name of the inline tokens foundry (e.g., `gingko`). This will pass the `--no-tokenizer --inline-tokens <foundry-name>` flags to `tei2korapxml` instead of the default `-s -tk` (sentence splitting and tokenization) flags:

```bash
make USE_INLINE_ANNOTATIONS_AS=gingko
```

### Configuring Active Annotators

You can specify which annotation layers to run and package by setting the `ANNOTATIONS` variable. By default, it runs:
`marmot-malt tree_tagger spacy corenlp opennlp wikidomain`

To enable gender annotation (using the `conllu-gender` tool), add `gender` to the list:

```bash
make ANNOTATIONS="marmot-malt tree_tagger spacy corenlp opennlp gender"
```

### Named-entity Recognition (CoreNLP)

The `corenlp` annotation can also recognize named entities (persons, locations,
organizations, other) and write them as a `corenlp/ne` layer, searchable in KorAP both
as whole multi-token entities (`<corenlp/ne=PER>`) and per token (`[corenlp/ne=PER]`).
This requires a korapxmltool version with NER support (`-N`), so it is off by default for now:

```bash
make CORENLP_NER=yes
```

The German CoreNLP models (POS tagger, parser and NER) are taken from the CoreNLP 3.9.2
models jar on Maven Central. Its NER model, `german.conll.germeval2014.hgc_175m_600`,
did best in a comparison on the GermEval 2014 test set (F1 79.2 on persons, locations
and organizations, against 68.7 for spaCy's `de_core_news_lg` and about 61 for the older
CoreNLP models) and is about 2.5 times faster than spaCy. korapxmltool normalizes the
tags to the short standard class names (`PER`, `LOC`, `ORG`, `MISC`; outside `O` tokens
are omitted) and stores each entity as a multi-token span in `corenlp/ne.xml`, indexed in
Krill as both spans and bare token annotations. An existing `build/*.corenlp.zip` is not
rebuilt when you switch NER on; delete it first.

### Topic-domain Classification (stand-off metadata)

`wikidomain` is a special annotation: instead of a per-text foundry zip it produces a
single *stand-off metadata* XML per corpus (`build/<corpus>.wikidomain.meta.xml`) holding
Wikipedia top-level topic-domain classifications, generated with the `korap/wiki-taxonomy`
Docker image. korapxmltool auto-detects these `.meta.xml` files and folds them into the
Krill index as a `wikidomain` keywords field, queryable per text in KorAP.

It is enabled by default. Such metadata-producing layers are listed in `META_ANNOTATIONS`
(default: `wikidomain`); everything else in `ANNOTATIONS` is treated as a foundry zip. To
build just the classifications without indexing:

```bash
make meta
```

To disable it, drop it from `ANNOTATIONS` (e.g. `make ANNOTATIONS="marmot-malt spacy"`).

## Prerequisites

* Java JRE 21 and 
* GNU Make
* Docker with compose

