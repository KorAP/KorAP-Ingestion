SHELL := /bin/bash
SRC_DIR ?= I5
KORAP_PORT ?= 64543

# Optional: path to a Kalamar-Instance-* checkout (e.g. ../Kalamar-Instance-IDS)
# whose customizations (config, custom templates, plugins) should be mounted
# into the kalamar container. The instance ships its own compose.instance.yaml
# describing what to mount where, so this project needs no knowledge of it.
#   make korap KALAMAR_INSTANCE=../Kalamar-Instance-IDS
KALAMAR_INSTANCE ?=
KALAMAR_INSTANCE_DIR := $(abspath $(KALAMAR_INSTANCE))

# Directory with Kalamar templates describing your own corpus, mounted into the
# kalamar container. Put a doc/corpus.html.ep page there to replace Kalamar's
# placeholder corpus page; KorAP-Docker's custom/README.md lists the available
# templates and ships examples. The directory is created on demand.
#   make korap KALAMAR_TEMPLATES=my-corpus-docs
KALAMAR_TEMPLATES ?= custom
KALAMAR_TEMPLATES_DIR := $(abspath $(KALAMAR_TEMPLATES))

# Optional: override the kalamar container image (e.g. a locally built tag).
# The instance's compose.instance.yaml already defaults to a renderer-capable
# image; set this to test a specific build, e.g.
#   make korap KALAMAR_INSTANCE=../Kalamar-Instance-IDS KALAMAR_IMAGE=korap/kalamar:v0.66-alpha-large
KALAMAR_IMAGE ?=

# Discover all *.i5.xml files in SRC_DIR, excluding inlined tagged copies (*-TAG.i5.xml)
I5_FILES := $(filter-out %-TAG.i5.xml,$(wildcard $(SRC_DIR)/*.i5.xml))
BASENAMES := $(patsubst %.i5.xml,%,$(notdir $(I5_FILES)))

# Standard TEI P5 support
TEI_DIR ?= TEI
TEI_FILES := $(wildcard $(TEI_DIR)/*.xml)
# Same files as seen from inside the container (the dir is mounted at /input).
TEI_INPUTS := $(patsubst $(TEI_DIR)/%,/input/%,$(TEI_FILES))
TEI_ZIP_NAME ?= tei
TEI_FLAGS ?= --auto-textsigle 'TEI/XYZ.00001' # --xmlid-to-textsigle '([A-Z]+)\.(.*)\.([0-9]+)\.*([0-9])@$$1/$$2/$$3$$4'

# If set to a foundry name (e.g. gingko), tei2korapxml will use inline annotations and tokens from the source XML
USE_INLINE_ANNOTATIONS_AS ?=
TEI2KORAPXML_FLAGS ?= $(if $(USE_INLINE_ANNOTATIONS_AS),--no-tokenizer --inline-tokens $(USE_INLINE_ANNOTATIONS_AS),-s -tk)

ifneq ($(TEI_FILES),)
BASENAMES += $(TEI_ZIP_NAME)
endif

BUILD_DIR = build
TARGET_DIR ?= ./target
MAX_THREADS ?= 8 # $(shell nproc)
MAKE ?= make -j $(shell nproc)
# KORAPXMLTOOL_HEAP ?= $(shell echo "$$(($(MAX_THREADS) * 2500))")
KORAPXMLTOOL_VERSION ?= 4.4.1
KORAPXMLTOOL_STAMP := lib/.korapxmltool-$(KORAPXMLTOOL_VERSION).stamp
KORAPXMLTOOL_URL ?= https://github.com/KorAP/korapxmltool/releases/download/v$(KORAPXMLTOOL_VERSION)/korapxmltool
KORAPXMLTOOL ?= ./bin/korapxmltool
KORAPXMLTOOL_MODELS_PATH ?= models
DOCKER_CPU_SHARES ?= # e.g. 512 for lower priority (default Docker value is 1024)
KORAP_DOCKER_COMPOSE ?= https://raw.githubusercontent.com/KorAP/KorAP-Docker/master/compose.yaml
# Index with the Kustvakt image that KorAP-Docker runs, as Kustvakt 2 cannot use
# the indexes of Kustvakt 1.x and vice versa (looked up once, when first needed)
KUSTVAKT_IMAGE ?= $(eval KUSTVAKT_IMAGE := $(shell curl -sf $(KORAP_DOCKER_COMPOSE) | sed -n 's|.*\(docker\.io/korap/kustvakt:[^"}]*\).*|\1|p' | head -1))$(KUSTVAKT_IMAGE)

.DELETE_ON_ERROR:

.PHONY: all clean test index korap check-src pre-krill krill meta check-index

.PRECIOUS: $(BUILD_DIR)/%.zip $(BUILD_DIR)/%.tree_tagger.zip $(BUILD_DIR)/%.marmot-malt.zip $(BUILD_DIR)/%.spacy.zip $(BUILD_DIR)/%.corenlp.zip $(BUILD_DIR)/%.cmc.zip $(BUILD_DIR)/%.opennlp.zip $(BUILD_DIR)/%.meta.xml $(BUILD_DIR)/%.wikidomain.meta.xml $(BUILD_DIR)/%.krill.tar %.i5.xml

all: check-src korap

index: check-src $(TARGET_DIR)/index
	@$(MAKE) --no-print-directory check-index

# An index for another Kustvakt than KorAP-Docker's (e.g. of Kustvakt 1.x for
# Kustvakt 2) is moved aside and rebuilt from the Krill tars, or, without them,
# upgraded with the index upgrade tool of Krill in the Kustvakt image.
check-index:
	@test -d $(TARGET_DIR)/index || exit 0; \
	docker run --rm -v '$(abspath $(TARGET_DIR))/index:/index:ro,z' $(KUSTVAKT_IMAGE) \
	  krill-index-upgrade.jar check /index; status=$$?; \
	if [ $$status = 3 ] || [ $$status = 4 ]; then \
	  old=index.$$(date +%Y%m%d%H%M%S); mv $(TARGET_DIR)/index $(TARGET_DIR)/$$old; \
	  if ls $(BUILD_DIR)/*.krill.tar >/dev/null 2>&1; then \
	    echo "Rebuilding the index for $(KUSTVAKT_IMAGE), keeping the old one in $(TARGET_DIR)/$$old"; \
	    $(MAKE) --no-print-directory $(TARGET_DIR)/index; \
	  elif [ $$status = 3 ]; then \
	    echo "Upgrading the index for $(KUSTVAKT_IMAGE), keeping the old one in $(TARGET_DIR)/$$old"; \
	    docker run --rm -u $$(id -u):$$(id -g) -v '$(abspath $(TARGET_DIR)):/target:z' $(KUSTVAKT_IMAGE) \
	      krill-index-upgrade.jar upgrade /target/$$old /target/index; \
	  else \
	    mv $(TARGET_DIR)/$$old $(TARGET_DIR)/index; \
	    echo "No Krill tars in $(BUILD_DIR) to rebuild the index for $(KUSTVAKT_IMAGE) from"; exit 1; \
	  fi; \
	elif [ $$status != 0 ] && [ $$status != 5 ]; then \
	  echo "Cannot check the index with $(KUSTVAKT_IMAGE) (before Kustvakt 2.0.1?), using it as it is"; \
	fi

check-src:
	@if [ ! -d "$(SRC_DIR)" ] && [ ! -d "$(TEI_DIR)" ]; then \
		echo "Error: Neither SRC_DIR '$(SRC_DIR)' nor TEI_DIR '$(TEI_DIR)' exists."; \
		echo "Please place your .i5.xml files in '$(SRC_DIR)' or your TEI .xml files in '$(TEI_DIR)'."; \
		exit 1; \
	fi
	@if [ -z "$$(find "$(SRC_DIR)" -maxdepth 1 -name '*.i5.xml' ! -name '*-TAG.i5.xml' -print -quit 2>/dev/null)" ] && \
	    [ -z "$$(find "$(TEI_DIR)" -maxdepth 1 -name '*.xml' -print -quit 2>/dev/null)" ]; then \
		echo "Error: No .i5.xml files found in '$(SRC_DIR)' and no .xml files found in '$(TEI_DIR)'."; \
		exit 1; \
	fi

$(BUILD_DIR)/%.zip: $(SRC_DIR)/%.i5.xml
	mkdir -p $(BUILD_DIR)
	docker run --rm -i $(if $(DOCKER_CPU_SHARES),--cpu-shares $(DOCKER_CPU_SHARES)) korap/tei2korapxml:latest -l warn $(TEI2KORAPXML_FLAGS) - < $< > $@ 2> >(tee $(@:.zip=.log) >&2)
#	docker run --rm $(if $(DOCKER_CPU_SHARES),--cpu-shares $(DOCKER_CPU_SHARES)) -v $(abspath $<):/input.i5.xml:ro korap/tei2korapxml:latest --progress -l warn $(TEI2KORAPXML_FLAGS) /input.i5.xml > $@ 2> >(tee $(@:.zip=.log) >&2)
	printf "%s\t%s\n" "$$(grep -c '<idsText ' $<)" "$$(unzip -l $@ | grep data.xml | wc -l)"

$(BUILD_DIR)/$(TEI_ZIP_NAME).zip: $(TEI_FILES)
	mkdir -p $(BUILD_DIR)
	docker run --rm $(if $(DOCKER_CPU_SHARES),--cpu-shares $(DOCKER_CPU_SHARES)) -v "$(abspath $(TEI_DIR)):/input:ro" korap/tei2korapxml:latest -l warn $(TEI2KORAPXML_FLAGS) $(TEI_FLAGS) $(TEI_INPUTS) > $@ 2> >(tee $(@:.zip=.log) >&2)
	printf "%s\t%s\n" "$$(cat $^ | grep -c '<teiHeader')" "$$(unzip -l $@ | grep data.xml | wc -l)"


$(BUILD_DIR)/%.tree_tagger.zip: $(BUILD_DIR)/%.zip | bin/korapxmltool
	$(KORAPXMLTOOL) -j 1 -T treetagger -t zip --force -D $(BUILD_DIR) $<
#	 $(KORAPXMLTOOL) $< | pv | docker run --rm -i korap/conllu2treetagger -l german | conllu2korapxml > $@

$(BUILD_DIR)/%.spacy.zip: $(BUILD_DIR)/%.zip | bin/korapxmltool
	$(KORAPXMLTOOL) -P spacy -t zip --force -D $(BUILD_DIR) $<

$(KORAPXMLTOOL_STAMP):
	mkdir -p lib
	touch $@

# A new KORAPXMLTOOL_VERSION re-downloads the tool, but does not rebuild existing
# artifacts, as these depend on it order-only.
bin/korapxmltool: $(KORAPXMLTOOL_STAMP)
	mkdir -p bin
	curl -fsSL -o $@.tmp $(KORAPXMLTOOL_URL)
	chmod +x $@.tmp
	mv $@.tmp $@

bin/conllu-gender:
	mkdir -p bin
	curl -sL -o $@ https://github.com/KorAP/conllu-gender/releases/latest/download/conllu-gender
	chmod +x $@

$(KORAPXMLTOOL_MODELS_PATH)/de.marmot:
	mkdir -p $(KORAPXMLTOOL_MODELS_PATH)
	curl -sL -o $@ https://cistern.cis.lmu.de/marmot/models/CURRENT/spmrl/de.marmot

$(KORAPXMLTOOL_MODELS_PATH)/german.mco:
	mkdir -p $(KORAPXMLTOOL_MODELS_PATH)
	curl -sL -o $@  https://corpora.ids-mannheim.de/tools/$@

$(KORAPXMLTOOL_MODELS_PATH)/dereko_domains_s.classifier:
	mkdir -p $(KORAPXMLTOOL_MODELS_PATH)
	curl -sL -o $@ https://corpora.ids-mannheim.de/tools/models/$@

# CoreNLP's German models (POS tagger, parser and named-entity recognizer) are all
# taken from the CoreNLP 3.9.2 models jar on Maven Central.
CORENLP_MODELS_JAR := $(KORAPXMLTOOL_MODELS_PATH)/stanford-corenlp-3.9.2-models-german.jar
CORENLP_NER_MODEL := $(KORAPXMLTOOL_MODELS_PATH)/german.conll.germeval2014.hgc_175m_600.crf.ser.gz

$(CORENLP_MODELS_JAR):
	mkdir -p $(KORAPXMLTOOL_MODELS_PATH)
	curl -fsSL -o $@ https://repo1.maven.org/maven2/edu/stanford/nlp/stanford-corenlp/3.9.2/stanford-corenlp-3.9.2-models-german.jar

$(KORAPXMLTOOL_MODELS_PATH)/german-fast.tagger $(KORAPXMLTOOL_MODELS_PATH)/germanSR.ser.gz $(CORENLP_NER_MODEL): | $(CORENLP_MODELS_JAR)
	unzip -o -j -d $(KORAPXMLTOOL_MODELS_PATH) $(CORENLP_MODELS_JAR) '*/$(notdir $@)'

$(KORAPXMLTOOL_MODELS_PATH)/de-pos-maxent.bin:
	mkdir -p $(KORAPXMLTOOL_MODELS_PATH)
	curl -fsSL -o $@ https://sourceforge.net/projects/opennlp/files/models-1.5/de-pos-maxent.bin/download

$(BUILD_DIR)/%.marmot-malt.zip: $(BUILD_DIR)/%.zip $(KORAPXMLTOOL_MODELS_PATH)/de.marmot $(KORAPXMLTOOL_MODELS_PATH)/german.mco | bin/korapxmltool
	$(KORAPXMLTOOL) -T marmot:models/de.marmot -P malt:models/german.mco -t zip --force -D $(BUILD_DIR) $<

# Named-entity recognition in the corenlp foundry (corenlp/ne.xml), off by default
# until a korapxmltool release supports it (-N). Enable with CORENLP_NER=yes.
# Entities are written as multi-token spans with short standard tags (PER, LOC,
# ORG, MISC) and indexed as both spans (<corenlp/ne=PER>) and bare token terms
# ([corenlp/ne=PER]).
CORENLP_NER ?= no
CORENLP_NER_FLAGS ?=
CORENLP_NER_PREREQ := $(if $(filter yes,$(CORENLP_NER)),$(CORENLP_NER_MODEL))
CORENLP_NER_ARGS := $(if $(filter yes,$(CORENLP_NER)),-N corenlp:$(CORENLP_NER_MODEL) $(CORENLP_NER_FLAGS))

$(BUILD_DIR)/%.corenlp.zip: $(BUILD_DIR)/%.zip $(KORAPXMLTOOL_MODELS_PATH)/german-fast.tagger $(KORAPXMLTOOL_MODELS_PATH)/germanSR.ser.gz $(CORENLP_NER_PREREQ) | bin/korapxmltool
	$(KORAPXMLTOOL) -T corenlp:$(KORAPXMLTOOL_MODELS_PATH)/german-fast.tagger -P corenlp:$(KORAPXMLTOOL_MODELS_PATH)/germanSR.ser.gz $(CORENLP_NER_ARGS) -t zip --force -D $(BUILD_DIR) $<

$(BUILD_DIR)/%.opennlp.zip: $(BUILD_DIR)/%.zip $(KORAPXMLTOOL_MODELS_PATH)/de-pos-maxent.bin | bin/korapxmltool
	$(KORAPXMLTOOL) -T opennlp:$(KORAPXMLTOOL_MODELS_PATH)/de-pos-maxent.bin -t zip --force -D $(BUILD_DIR) $<

$(BUILD_DIR)/%.cmc.zip: $(BUILD_DIR)/%.zip | bin/korapxmltool
	$(KORAPXMLTOOL) -j 1 -A "docker run --rm -i korap/conllu-cmc -s" -l error -F cmc -t zip --force -D $(BUILD_DIR) $<

$(BUILD_DIR)/%.gender.zip: $(BUILD_DIR)/%.zip | bin/conllu-gender bin/korapxmltool
	$(KORAPXMLTOOL) -j 1 -A "bin/conllu-gender -s" -l WARNING -F gender -t zip --force -D $(BUILD_DIR) $<

# --- Stand-off metadata annotations -----------------------------------------
WIKI_TAXONOMY_IMAGE ?= korap/wiki-taxonomy:1.1.1

# Pass --gpus=all to GPU-capable docker runs when a CUDA GPU is usable, detected
# by nvidia-smi succeeding on the host. (The nvidia runtime is not listed in
# `docker info` when the Container Toolkit uses CDI, so we don't probe for it.)
# Probed once at parse time; override by setting GPU_FLAG (e.g. GPU_FLAG= to disable).
GPU_FLAG ?= $(shell if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then echo --gpus=all; fi)

# wiki-taxonomy >= 1.1.1 requires --model-type: the embeddings model only pays
# off with fp16 acceleration, i.e. on GPUs with tensor cores. Mirror the tool's
# own fp16 whitelist (FP16_FAST_GPUS in now_to_tei.py; a name list because e.g.
# GTX 16xx reports compute capability 7.5 despite lacking tensor cores) against
# the first GPU's name; unknown GPUs and CPU-only hosts get distilbert.
WIKI_TAXONOMY_FP16_GPUS ?= H100|H200|A100|A30|A40|A10|A16|L4|L40S|L40|T4|V100|RTX
WIKI_TAXONOMY_MODEL_TYPE ?= $(shell if command -v nvidia-smi >/dev/null 2>&1 \
  && nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -n1 \
     | grep -qwE '$(WIKI_TAXONOMY_FP16_GPUS)'; \
  then echo embeddings; else echo distilbert; fi)

# Wikipedia top-level topic-domain classification (annotation: wikidomain).
# Unlike the foundry annotations this yields a single stand-off metadata XML per
# corpus, not a per-text zip. The model is baked into the image, so nothing to mount.
$(BUILD_DIR)/%.wikidomain.meta.xml: $(BUILD_DIR)/%.zip | bin/korapxmltool
	set -o pipefail; $(KORAPXMLTOOL) -t now $< \
	  | docker run --rm -i $(GPU_FLAG) $(if $(DOCKER_CPU_SHARES),--cpu-shares $(DOCKER_CPU_SHARES)) \
	      $(WIKI_TAXONOMY_IMAGE) --model-type $(WIKI_TAXONOMY_MODEL_TYPE) --topk 2 --threshold 0.4 > $@ 2> >(tee $(@:.xml=.log) >&2)

# udpipe target removed as requested
# %.ud.zip: %.zip
#	$(KORAPXMLTOOL) $< | pv | ./scripts/udpipe2 | conllu2korapxml > $@

# Active annotation layers to run and package into Krill. Most produce a per-text
# foundry zip; those also listed in META_ANNOTATIONS instead produce a single
# stand-off metadata XML per corpus (auto-detected by korapxmltool).
ANNOTATIONS ?= marmot-malt tree_tagger spacy corenlp opennlp wikidomain
META_ANNOTATIONS ?= wikidomain

# Build artifact produced by annotation $(2) for base $(1): a stand-off .meta.xml
# for meta-type annotations, otherwise a foundry .zip.
artifact = $(BUILD_DIR)/$(1).$(2).$(if $(filter $(2),$(META_ANNOTATIONS)),meta.xml,zip)
# Meta-type annotations that are actually active (must be passed to krill explicitly,
# since the recipe globs *.zip only).
ACTIVE_META := $(filter $(META_ANNOTATIONS),$(ANNOTATIONS))

KRILL_PREREQS := $(foreach base,$(BASENAMES),$(BUILD_DIR)/$(base).zip $(foreach ann,$(ANNOTATIONS),$(call artifact,$(base),$(ann))))

pre-krill: check-src $(KRILL_PREREQS)

# Build just the stand-off metadata layers without indexing.
meta: check-src $(foreach base,$(BASENAMES),$(foreach ann,$(ACTIVE_META),$(BUILD_DIR)/$(base).$(ann).meta.xml))

# The base zip, every annotation zip, and every stand-off meta XML are folded into
# one Krill tar. korapxmltool auto-detects the .meta.xml stand-off inputs.
$(BUILD_DIR)/%.krill.tar: $(BUILD_DIR)/%.zip $(foreach ann,$(ANNOTATIONS),$(call artifact,%,$(ann))) | bin/korapxmltool
	$(KORAPXMLTOOL) --non-word-tokens -f -t krill -D $(BUILD_DIR) $(basename $<)*.zip $(foreach ann,$(ACTIVE_META),$(BUILD_DIR)/$*.$(ann).meta.xml)

krill: $(foreach base,$(BASENAMES),$(BUILD_DIR)/$(base).krill.tar) 

$(TARGET_DIR)/index: $(foreach base,$(BASENAMES),$(BUILD_DIR)/$(base).krill.tar) 
	@test -n '$(KUSTVAKT_IMAGE)' || { echo "No Kustvakt image in $(KORAP_DOCKER_COMPOSE), set KUSTVAKT_IMAGE"; exit 1; }
	@# The Indexer cannot add to an index for another Kustvakt: move it aside
	@test ! -d $@ || { docker run --rm -v '$(abspath $@):/index:ro,z' $(KUSTVAKT_IMAGE) krill-index-upgrade.jar check /index; \
	  status=$$?; if [ $$status = 3 ] || [ $$status = 4 ]; then old=$@.$$(date +%Y%m%d%H%M%S); mv $@ $$old; \
	  echo "Rebuilding the index for $(KUSTVAKT_IMAGE), keeping the old one in $$old"; fi; }
	mkdir -p $(TARGET_DIR)
	docker run --rm -u $$(id -u):$$(id -g) -v '$(abspath $(BUILD_DIR)):/build:ro,z' -v '$(abspath $(TARGET_DIR)):/target:z' $(KUSTVAKT_IMAGE) \
	  Krill-Indexer.jar -c /kustvakt/data/kustvakt-lite.conf --progress -i $(addprefix /build/,$(notdir $^)) -o /target/$(notdir $@)

korap: check-src $(TARGET_DIR)/index
	@$(MAKE) --no-print-directory check-index
	mkdir -p '$(KALAMAR_TEMPLATES_DIR)'
	curl -s $(KORAP_DOCKER_COMPOSE) | sed 's/64543:64543/$(KORAP_PORT):64543/g' | COMPOSE_PROFILES='export,open,lite' INDEX='$(abspath $(TARGET_DIR))/index' KALAMAR_TEMPLATES='$(KALAMAR_TEMPLATES_DIR)' $(if $(KALAMAR_INSTANCE),KALAMAR_INSTANCE_DIR='$(KALAMAR_INSTANCE_DIR)') $(if $(KALAMAR_IMAGE),KALAMAR_IMAGE='$(KALAMAR_IMAGE)') docker compose -p korap -f - $(if $(KALAMAR_INSTANCE),-f '$(KALAMAR_INSTANCE_DIR)/compose.instance.yaml') up

$(TARGET_DIR)/index.tar.xz: $(TARGET_DIR)/index
	tar -I 'xz -T0' -C $(dir $<) -cf $@ $(notdir $<)

clean:
	rm -rf $(BUILD_DIR) $(TARGET_DIR)
