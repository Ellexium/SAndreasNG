
/* global angular, bngApi */
'use strict';

angular.module('beamng.apps').directive('ellexiumOrbitSettings', [function () {
  return {
    templateUrl: '/ui/modules/apps/ellexiumOrbitSettings/template.html',
    replace: true,
    restrict: 'EA',

    controller: ['$scope', '$timeout', function ($scope, $timeout) {
      const DEFAULT_CATEGORIES = [
        'All', 'View Adjustment', 'Auto-Centering', 'Framing',
        'Speed Effects',
        'Uncategorized'
      ];
      const CATEGORY_DISPLAY_NAME_BY_CATEGORY = {
        All: 'All', 'View Adjustment': 'View Adjustment',
        'Auto-Centering': 'Auto-Centering', Framing: 'Framing',
        'Speed Effects': 'Speed Effects',
        Uncategorized: 'Uncategorized'
      };
      function getCategoryDisplayName(category) {
        return CATEGORY_DISPLAY_NAME_BY_CATEGORY[category] || category;
      }
      $scope.getCategoryDisplayName = getCategoryDisplayName;
      const CATEGORY_ICON_BASE_PATHS = [
        '/ui/modules/apps/ellexiumorbitsettings/icons/',
        '/ui/modules/apps/ellexiumOrbitSettings/icons/'
      ];
      const CATEGORY_ICON_EXTENSIONS = ['png'];
      const CATEGORY_ICON_FILE_BY_CATEGORY = {
        All: 'all', 'View Adjustment': 'viewadjustment',
        'Auto-Centering': 'autocentering', Framing: 'framing',
'Speed Effects': 'speedeffects',
        Uncategorized: 'miscadvanced'
      };
      
      $scope.categories = DEFAULT_CATEGORIES.slice();
      $scope.definitions = {};
      $scope.values = {};
      $scope.settingsList = [];
      $scope.selectedCategory = 'All';
      $scope.selectedSetting = null;
      $scope.selectedKey = null;
      $scope.searchText = '';
      $scope.collapseDescriptions = false;
      $scope.uiCollapsed = false;
      $scope.categoryNamesCollapsed = false;
      $scope.collapsedTitleBarWidth = 248;
      $scope.sortMode = 'category';
      $scope.workingValue = null;
      $scope.workingNumberValue = 0;
      $scope.workingSwitchValue = false;
      $scope.workingTextValue = '';
      $scope.dirtyByKey = {};
      $scope.statusText = 'Loading settings...';
      $scope.animatedVisibleSettings = [];
      $scope.animatedCategories = [];
      $scope.detailCardsAnimating = false;
      $scope.undoStack = [];
      $scope.redoStack = [];
      $scope.presetBuiltin = [];
      $scope.presetCustom = [];
      $scope.presetListOpen = false;
      $scope.presetSaveOpen = false;
      $scope.presetName = '';
      $scope.presetAuthor = '';
      $scope.presetNameInvalidFlash = false;
      $scope.presetNameInvalidReason = '';
      $scope.presetAuthorInvalidFlash = false;
      $scope.presetAuthorInvalidReason = '';
      $scope.presetStatus = '';
      $scope.presetDropupStyle = {};

      let visibleListAnimTimer = null;
      let categoryListAnimTimer = null;
      let detailCardsAnimTimer = null;
      let settingCommitSequence = 0;
      const settingCommitSequenceByKey = {};
      const VISIBLE_LIST_ANIM_MS = 190;
      const CATEGORY_LIST_ANIM_MS = 190;
      const DETAIL_CARDS_ANIM_MS = 260;
      const UNDO_SLIDER_COALESCE_MS = 400;
      const UNDO_STACK_LIMIT = 80;
      const UI_STATE_STORAGE_KEY = 'ellexiumOrbitSettings.uiState.v3';
      const UI_STATE_SAVE_DEBOUNCE_MS = 150;
      const UI_STATE_SCROLL_DEBOUNCE_MS = 120;
      const CATEGORY_NAME_COLLAPSE_WIDTH = 810;
      const IDLE_STATUS_TEXT = 'By Ellexium (Day420)';
      const IDLE_STATUS_DELAY_MS = 5000;

      let uiStateSaveTimer = null;
      let uiStateScrollSaveTimer = null;
      let uiStateScrollRestoreTimer = null;
      let uiStateRestored = false;
      let uiStateScrollListenersInstalled = false;
      let uiStateScrollUnbinders = [];
      let pendingScrollRestore = null;
      let pendingSelectionRestore = null;
      let manualSettingsScrollResetActive = false;
      let settingsListReady = false;
      let settingsMetadataLoaded = false;
      let restoringInitialSelection = true;
      let categoryNameResizeObserver = null;
      let categoryNameResizeUnbinder = null;
      let categoryNameResizeInstallTimer = null;
      let categoryNameResizePollTimer = null;
      let idleStatusTimer = null;

      function cancelIdleStatusTimer() {
        if (idleStatusTimer) {
          $timeout.cancel(idleStatusTimer);
          idleStatusTimer = null;
        }
      }

      function scheduleIdleStatusText() {
        cancelIdleStatusTimer();

        idleStatusTimer = $timeout(function () {
          idleStatusTimer = null;

          if ($scope.statusText !== IDLE_STATUS_TEXT) {
            $scope.statusText = IDLE_STATUS_TEXT;
          }
        }, IDLE_STATUS_DELAY_MS);
      }

      $scope.$watch('statusText', function (newValue) {
        if (newValue === IDLE_STATUS_TEXT) {
          cancelIdleStatusTimer();
          return;
        }

        scheduleIdleStatusText();
      });

      $scope.$on('$destroy', function () {
        cancelIdleStatusTimer();
      });

      function slugifyCategoryIconName(categoryName) {
        return String(categoryName || '')
          .trim()
          .toLowerCase()
          .replace(/&/g, 'and')
          .replace(/\//g, '-')
          .replace(/[^a-z0-9]+/g, '-')
          .replace(/^-+|-+$/g, '');
      }

      function getCategoryIconFileBase(categoryName) {
        const name = String(categoryName || '');
        return CATEGORY_ICON_FILE_BY_CATEGORY[name] || slugifyCategoryIconName(name);
      }

      function getCategoryIconBackgroundImage(categoryName) {
        const fileBase = getCategoryIconFileBase(categoryName);

        if (!fileBase) {
          return '';
        }

        const urls = [];

        CATEGORY_ICON_BASE_PATHS.forEach(function (basePath) {
          CATEGORY_ICON_EXTENSIONS.forEach(function (extension) {
            urls.push('url("' + basePath + fileBase + '.' + extension + '")');
          });
        });

        return urls.join(', ');
      }

      function getOrbitSettingsRootElement() {
        if (!document || !document.querySelector) {
          return null;
        }

        return document.querySelector('.elx-orbit-settings-root');
      }

      function readOrbitSettingsRootWidth() {
        const rootElement = getOrbitSettingsRootElement();

        if (rootElement && rootElement.getBoundingClientRect) {
          const rect = rootElement.getBoundingClientRect();

          if (rect && rect.width > 0) {
            return rect.width;
          }
        }

        return window.innerWidth || document.documentElement.clientWidth || 1280;
      }

      function updateCollapsedTitleBarWidth() {
        const rootElement = getOrbitSettingsRootElement();

        if (!rootElement || !rootElement.querySelector) {
          return;
        }

        const titleElement = rootElement.querySelector('.elx-title-main');
        const actionsElement = rootElement.querySelector('.elx-title-actions');
        const collapseButton = rootElement.querySelector('.elx-collapse-button');

        if (!titleElement || !titleElement.getBoundingClientRect) {
          return;
        }

        const titleRect = titleElement.getBoundingClientRect();
        const actionsRect = actionsElement && actionsElement.getBoundingClientRect
          ? actionsElement.getBoundingClientRect()
          : { width: 0 };
        const buttonRect = collapseButton && collapseButton.getBoundingClientRect
          ? collapseButton.getBoundingClientRect()
          : { width: 0 };

        // IMPORTANT:
        // When the app is restored from localStorage as already-collapsed, the
        // ResizeObserver can fire while the header is still width-constrained.
        // Rect widths may then report a clipped value, and repeatedly accepting
        // the smaller measurement can shrink the title bar until the expand
        // button disappears. Use scrollWidth/clientWidth/button minimums, then
        // never shrink the stored collapsed width while the UI is already collapsed.
        const titleWidth = Math.max(
          titleElement.scrollWidth || 0,
          titleElement.clientWidth || 0,
          titleRect && titleRect.width || 0
        );

        const buttonWidth = Math.max(
          collapseButton ? collapseButton.scrollWidth || 0 : 0,
          collapseButton ? collapseButton.clientWidth || 0 : 0,
          buttonRect && buttonRect.width || 0,
          32
        );

        const actionsWidth = Math.max(
          actionsElement ? actionsElement.scrollWidth || 0 : 0,
          actionsElement ? actionsElement.clientWidth || 0 : 0,
          actionsRect && actionsRect.width || 0,
          buttonWidth
        );

        const minSafeCollapsedWidth = 232;
        const calculatedWidth = Math.ceil(
          titleWidth
          + actionsWidth
          + 12
          + 12
          + 8
          + 10
        );

        const currentWidth = Number($scope.collapsedTitleBarWidth) || 248;
        let collapsedWidth = Math.max(calculatedWidth, minSafeCollapsedWidth);

        if ($scope.uiCollapsed === true) {
          collapsedWidth = Math.max(collapsedWidth, currentWidth, minSafeCollapsedWidth);
        }

        if (collapsedWidth > 0 && Math.abs(currentWidth - collapsedWidth) > 1) {
          $scope.collapsedTitleBarWidth = collapsedWidth;

          if (!$scope.$$phase) {
            $scope.$applyAsync();
          }
        }
      }

      function updateCategoryNameCollapseState() {
        const nextCollapsed = readOrbitSettingsRootWidth() < CATEGORY_NAME_COLLAPSE_WIDTH;

        if ($scope.categoryNamesCollapsed === nextCollapsed) {
          return;
        }

        $scope.categoryNamesCollapsed = nextCollapsed;

        if (!$scope.$$phase) {
          $scope.$applyAsync();
        }
      }

      function installCategoryNameCollapseWatcher() {
        const rootElement = getOrbitSettingsRootElement();

        updateCollapsedTitleBarWidth();
        updateCategoryNameCollapseState();

        if (rootElement && window.ResizeObserver) {
          categoryNameResizeObserver = new ResizeObserver(function () {
            updateCollapsedTitleBarWidth();
            updateCategoryNameCollapseState();
          });

          categoryNameResizeObserver.observe(rootElement);
        } else if (window && window.setInterval) {
          categoryNameResizePollTimer = window.setInterval(function () {
            updateCollapsedTitleBarWidth();
            updateCategoryNameCollapseState();
          }, 180);
        }

        if (window && window.addEventListener) {
          const handleResize = function () {
            updateCollapsedTitleBarWidth();
            updateCategoryNameCollapseState();
          };

          window.addEventListener('resize', handleResize);
          categoryNameResizeUnbinder = function () {
            window.removeEventListener('resize', handleResize);
          };
        }
      }

      $scope.getCategoryIconStyle = function (categoryName) {
        const backgroundImage = getCategoryIconBackgroundImage(categoryName);

        if (!backgroundImage) {
          return {};
        }

        return {
          backgroundImage: backgroundImage
        };
      };

      function safeApply(fn) {
        $timeout(fn || function () {}, 0);
      }

      function safeParseJson(text, fallback) {
        try {
          return JSON.parse(text);
        } catch (err) {
          return fallback;
        }
      }

      function safeLocalStorageGet(key) {
        try {
          return window.localStorage ? window.localStorage.getItem(key) : null;
        } catch (err) {
          return null;
        }
      }

      function safeLocalStorageSet(key, value) {
        try {
          if (window.localStorage) {
            window.localStorage.setItem(key, value);
          }
        } catch (err) {
          console.warn('[ellexiumOrbitSettings] Could not save UI state:', err);
        }
      }

      function compactHistoryStack(stack) {
        return (Array.isArray(stack) ? stack : [])
          .slice(-UNDO_STACK_LIMIT)
          .map(function (action) {
            if (!action) {
              return null;
            }

            if (action.type === 'bulk' || Array.isArray(action.changes)) {
              const changes = (Array.isArray(action.changes) ? action.changes : [])
                .map(function (change) {
                  if (!change || !change.key) {
                    return null;
                  }

                  return {
                    key: String(change.key),
                    title: change.title == null ? '' : String(change.title),
                    settingType: change.settingType == null ? '' : String(change.settingType),
                    oldValue: change.oldValue,
                    newValue: change.newValue,
                    settingSnapshot: change.settingSnapshot && typeof change.settingSnapshot === 'object'
                      ? {
                          key: change.settingSnapshot.key == null ? String(change.key) : String(change.settingSnapshot.key),
                          title: change.settingSnapshot.title == null ? '' : String(change.settingSnapshot.title),
                          settingType: change.settingSnapshot.settingType == null ? '' : String(change.settingSnapshot.settingType),
                          default: change.settingSnapshot.default,
                          category: change.settingSnapshot.category == null ? '' : String(change.settingSnapshot.category),
                        }
                      : null
                  };
                })
                .filter(Boolean);

              if (changes.length <= 0) {
                return null;
              }

              return {
                type: 'bulk',
                title: action.title == null ? 'Preset load' : String(action.title),
                sourceLabel: action.sourceLabel == null ? 'preset' : String(action.sourceLabel),
                presetName: action.presetName == null ? '' : String(action.presetName),
                presetSource: action.presetSource == null ? '' : String(action.presetSource),
                presetFileName: action.presetFileName == null ? '' : String(action.presetFileName),
                createdAt: Number(action.createdAt) || 0,
                touchedAt: Number(action.touchedAt) || 0,
                description: action.description == null ? '' : String(action.description),
                changes: changes
              };
            }

            if (!action.key) {
              return null;
            }

            return {
              key: String(action.key),
              title: action.title == null ? '' : String(action.title),
              settingType: action.settingType == null ? '' : String(action.settingType),
              sourceLabel: action.sourceLabel == null ? 'change' : String(action.sourceLabel),
              oldValue: action.oldValue,
              newValue: action.newValue,
              createdAt: Number(action.createdAt) || 0,
              touchedAt: Number(action.touchedAt) || 0,
              description: action.description == null ? '' : String(action.description),
              settingSnapshot: action.settingSnapshot && typeof action.settingSnapshot === 'object'
                ? {
                    key: action.settingSnapshot.key == null ? String(action.key) : String(action.settingSnapshot.key),
                    title: action.settingSnapshot.title == null ? '' : String(action.settingSnapshot.title),
                    settingType: action.settingSnapshot.settingType == null ? '' : String(action.settingSnapshot.settingType),
                    default: action.settingSnapshot.default,
                    category: action.settingSnapshot.category == null ? '' : String(action.settingSnapshot.category),
                  }
                : null
            };
          })
          .filter(Boolean);
      }

      function sanitizeHistoryStack(stack) {
        return compactHistoryStack(stack).map(function (action) {
          action.description = action.description || describeHistoryAction(action);
          return action;
        });
      }

      function getUiScrollElements() {
        return {
          categories: document.querySelector('.elx-category-scroll'),
          settings: document.querySelector('.elx-settings-scroll'),
          detail: document.querySelector('.elx-detail-scroll')
        };
      }

      function readScrollPositions() {
        const els = getUiScrollElements();

        return {
          categories: els.categories ? els.categories.scrollTop : 0,
          settings: els.settings ? els.settings.scrollTop : 0,
          detail: els.detail ? els.detail.scrollTop : 0
        };
      }

      function applyScrollPositions(scroll) {
        if (!scroll || typeof scroll !== 'object') {
          return;
        }

        const els = getUiScrollElements();

        if (els.categories) {
          els.categories.scrollTop = Math.max(Number(scroll.categories) || 0, 0);
        }

        if (els.settings) {
          els.settings.scrollTop = Math.max(Number(scroll.settings) || 0, 0);
        }

        if (els.detail) {
          els.detail.scrollTop = Math.max(Number(scroll.detail) || 0, 0);
        }
      }

      function forceSettingsScrollTopZero() {
        const els = getUiScrollElements();

        if (els.settings) {
          els.settings.scrollTop = 0;
        }
      }

      function cancelPendingScrollRestore() {
        if (uiStateScrollRestoreTimer) {
          $timeout.cancel(uiStateScrollRestoreTimer);
          uiStateScrollRestoreTimer = null;
        }
      }

      function requestManualSettingsScrollReset() {
        const currentScroll = readScrollPositions();

        manualSettingsScrollResetActive = true;
        pendingScrollRestore = {
          categories: currentScroll.categories || 0,
          settings: 0,
          detail: currentScroll.detail || 0
        };

        cancelPendingScrollRestore();
        forceSettingsScrollTopZero();

        $timeout(function () {
          forceSettingsScrollTopZero();
        }, 0);

        $timeout(function () {
          forceSettingsScrollTopZero();
          manualSettingsScrollResetActive = false;
          saveUiStateNow();
        }, 40);
      }

      function restoreScrollPositionsSoon(scroll, delay) {
        pendingScrollRestore = scroll || pendingScrollRestore;

        if (!pendingScrollRestore) {
          return;
        }

        if (manualSettingsScrollResetActive === true) {
          pendingScrollRestore = {
            categories: Number(pendingScrollRestore.categories) || 0,
            settings: 0,
            detail: Number(pendingScrollRestore.detail) || 0
          };
        }

        cancelPendingScrollRestore();

        uiStateScrollRestoreTimer = $timeout(function () {
          applyScrollPositions(pendingScrollRestore);

          if (manualSettingsScrollResetActive === true) {
            forceSettingsScrollTopZero();
          }

          uiStateScrollRestoreTimer = null;
        }, delay == null ? 0 : delay);
      }

      function buildUiState() {
        return {
          version: 3,
          selectedCategory: $scope.selectedCategory || 'All',
          selectedKey: $scope.selectedKey || null,
          searchText: $scope.searchText || '',
          collapseDescriptions: $scope.collapseDescriptions === true,
          uiCollapsed: $scope.uiCollapsed === true,
          sortMode: $scope.sortMode || 'category',
          floatingPanels: {
            presetListOpen: $scope.presetListOpen === true,
            presetSaveOpen: $scope.presetSaveOpen === true,
          },
          presetName: $scope.presetName || '',
          presetAuthor: $scope.presetAuthor || '',
          undoStack: compactHistoryStack($scope.undoStack),
          redoStack: compactHistoryStack($scope.redoStack),
          scroll: readScrollPositions(),
          savedAt: Date.now ? Date.now() : new Date().getTime()
        };
      }

      function saveUiStateNow() {
        if (!uiStateRestored) {
          return;
        }

        // Do not let early Angular startup passes save over the good selection
        // while the real settings metadata is still loading.
        if (pendingSelectionRestore && settingsListReady !== true) {
          return;
        }

        safeLocalStorageSet(UI_STATE_STORAGE_KEY, JSON.stringify(buildUiState()));
      }

      function saveUiStateSoon(delay) {
        if (!uiStateRestored) {
          return;
        }

        if (uiStateSaveTimer) {
          $timeout.cancel(uiStateSaveTimer);
          uiStateSaveTimer = null;
        }

        uiStateSaveTimer = $timeout(function () {
          saveUiStateNow();
          uiStateSaveTimer = null;
        }, delay == null ? UI_STATE_SAVE_DEBOUNCE_MS : delay);
      }

      function restoreUiState() {
        const raw = safeLocalStorageGet(UI_STATE_STORAGE_KEY);
        const saved = raw ? safeParseJson(raw, null) : null;

        if (!saved || typeof saved !== 'object') {
          uiStateRestored = true;
          pendingSelectionRestore = null;
          restoringInitialSelection = false;
          return;
        }

        $scope.searchText = saved.searchText == null ? '' : String(saved.searchText);
        $scope.collapseDescriptions = saved.collapseDescriptions === true;
        $scope.uiCollapsed = saved.uiCollapsed === true;
        $scope.sortMode = saved.sortMode || 'category';

        const savedFloatingPanels = saved.floatingPanels && typeof saved.floatingPanels === 'object'
          ? saved.floatingPanels
          : {};

        $scope.presetListOpen = savedFloatingPanels.presetListOpen === true;
        $scope.presetSaveOpen = savedFloatingPanels.presetSaveOpen === true;

        // Only restore one preset panel at a time.
        if ($scope.presetSaveOpen === true) {
          $scope.presetListOpen = false;
        }

        $scope.presetName = saved.presetName == null ? '' : String(saved.presetName);
        if (saved.presetAuthor != null) {
          $scope.presetAuthor = String(saved.presetAuthor);
        }

        $scope.selectedCategory = saved.selectedCategory || 'All';
        $scope.selectedKey = saved.selectedKey || null;
        pendingSelectionRestore = {
          category: $scope.selectedCategory,
          key: $scope.selectedKey
        };
        $scope.undoStack = sanitizeHistoryStack(saved.undoStack);
        $scope.redoStack = sanitizeHistoryStack(saved.redoStack);
        pendingScrollRestore = saved.scroll || null;
        uiStateRestored = true;
      }

      function installUiStateScrollListeners() {
        if (uiStateScrollListenersInstalled) {
          return;
        }

        uiStateScrollListenersInstalled = true;

        $timeout(function () {
          const els = getUiScrollElements();

          function bind(el) {
            if (!el) {
              return;
            }

            const handler = function () {
              if (uiStateScrollSaveTimer) {
                $timeout.cancel(uiStateScrollSaveTimer);
                uiStateScrollSaveTimer = null;
              }

              uiStateScrollSaveTimer = $timeout(function () {
                saveUiStateNow();
                uiStateScrollSaveTimer = null;
              }, UI_STATE_SCROLL_DEBOUNCE_MS);
            };

            el.addEventListener('scroll', handler, { passive: true });
            uiStateScrollUnbinders.push(function () {
              el.removeEventListener('scroll', handler);
            });
          }

          bind(els.categories);
          bind(els.settings);
          bind(els.detail);
          restoreScrollPositionsSoon(pendingScrollRestore, 0);
        }, 0);
      }

      function triggerDetailCardsAnimation() {
        if (detailCardsAnimTimer) {
          $timeout.cancel(detailCardsAnimTimer);
          detailCardsAnimTimer = null;
        }

        $scope.detailCardsAnimating = false;

        $timeout(function () {
          $scope.detailCardsAnimating = true;

          // Keep detail scroll stable across Angular refresh/reload. Manual selection changes
          // still get persisted and restored by the UI-state system.
        }, 0);

        detailCardsAnimTimer = $timeout(function () {
          $scope.detailCardsAnimating = false;
          detailCardsAnimTimer = null;
        }, DETAIL_CARDS_ANIM_MS);
      }

      function engineLua(expr, cb) {
        if (!window.bngApi || !bngApi.engineLua) {
          console.warn('[ellexiumOrbitSettings] bngApi.engineLua unavailable:', expr);

          if (cb) {
            cb(null);
          }

          return;
        }

        try {
          const commandExpr = '(function() '
            + 'if not extensions.ellexiumOrbitCommands then extensions.load("ellexiumOrbitCommands") end; '
            + 'return ' + expr + ' end)()';
          bngApi.engineLua(commandExpr, function (result) {
            if (cb) {
              safeApply(function () {
                cb(result);
              });
            }
          });
        } catch (err) {
          console.warn('[ellexiumOrbitSettings] engineLua failed:', expr, err);

          if (cb) {
            cb(null);
          }
        }
      }

      function luaQuote(value) {
        return "'"
          + String(value == null ? '' : value)
            .replace(/\\/g, '\\\\')
            .replace(/'/g, "\\'")
            .replace(/\n/g, '\\n')
            .replace(/\r/g, '\\r')
          + "'";
      }

      const PRESET_NAME_ILLEGAL_CHARS_RE = /[<>:"\/\\|?*\x00-\x1F]/g;
      const PRESET_AUTHOR_ILLEGAL_CHARS_RE = /[<>:"\/\\|?*\x00-\x1F]/g;
      const PRESET_NAME_RESERVED_RE = /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i;
      let presetNameFlashTimer = null;
      let presetAuthorFlashTimer = null;

      function presetIllegalCharLabel(ch) {
        const labels = {
          '<': '<',
          '>': '>',
          ':': ':',
          '"': 'double quote',
          '/': '/',
          '\\': 'backslash',
          '|': '|',
          '?': '?',
          '*': '*'
        };

        if (labels[ch]) {
          return labels[ch];
        }

        return 'that character';
      }

      function flashPresetNameInvalid(message) {
        $scope.presetNameInvalidReason = message || 'That character cannot be used in a preset name.';
        $scope.presetStatus = $scope.presetNameInvalidReason;
        $scope.presetNameInvalidFlash = false;

        if (presetNameFlashTimer) {
          $timeout.cancel(presetNameFlashTimer);
          presetNameFlashTimer = null;
        }

        $timeout(function () {
          $scope.presetNameInvalidFlash = true;
        }, 0);

        presetNameFlashTimer = $timeout(function () {
          $scope.presetNameInvalidFlash = false;
          presetNameFlashTimer = null;
        }, 520);
      }

      function flashPresetAuthorInvalid(message) {
        $scope.presetAuthorInvalidReason = message || 'That character cannot be used in an author name.';
        $scope.presetStatus = $scope.presetAuthorInvalidReason;
        $scope.presetAuthorInvalidFlash = false;

        if (presetAuthorFlashTimer) {
          $timeout.cancel(presetAuthorFlashTimer);
          presetAuthorFlashTimer = null;
        }

        $timeout(function () {
          $scope.presetAuthorInvalidFlash = true;
        }, 0);

        presetAuthorFlashTimer = $timeout(function () {
          $scope.presetAuthorInvalidFlash = false;
          presetAuthorFlashTimer = null;
        }, 520);
      }

      function uniqueIllegalChars(found) {
        const unique = [];

        (found || []).forEach(function (ch) {
          if (unique.indexOf(ch) < 0) {
            unique.push(ch);
          }
        });

        return unique;
      }

      function illegalCharsMessage(label, unique) {
        const pretty = unique.length === 1
          ? presetIllegalCharLabel(unique[0])
          : unique.map(presetIllegalCharLabel).join(', ');

        return unique.length === 1
          ? (label + ' cannot use: ' + pretty)
          : (label + ' cannot use these characters: ' + pretty);
      }

      function sanitizePresetNameInput(value) {
        const raw = String(value == null ? '' : value);
        PRESET_NAME_ILLEGAL_CHARS_RE.lastIndex = 0;
        const found = raw.match(PRESET_NAME_ILLEGAL_CHARS_RE);
        PRESET_NAME_ILLEGAL_CHARS_RE.lastIndex = 0;
        const sanitized = raw.replace(PRESET_NAME_ILLEGAL_CHARS_RE, '');
        PRESET_NAME_ILLEGAL_CHARS_RE.lastIndex = 0;

        if (found && found.length) {
          flashPresetNameInvalid(illegalCharsMessage('Preset names', uniqueIllegalChars(found)));
          $scope._presetNameIllegalCharJustRemoved = true;
        }

        return sanitized;
      }

      function sanitizePresetAuthorInput(value) {
        const raw = String(value == null ? '' : value);
        PRESET_AUTHOR_ILLEGAL_CHARS_RE.lastIndex = 0;
        const found = raw.match(PRESET_AUTHOR_ILLEGAL_CHARS_RE);
        PRESET_AUTHOR_ILLEGAL_CHARS_RE.lastIndex = 0;
        const sanitized = raw.replace(PRESET_AUTHOR_ILLEGAL_CHARS_RE, '');
        PRESET_AUTHOR_ILLEGAL_CHARS_RE.lastIndex = 0;

        if (found && found.length) {
          flashPresetAuthorInvalid(illegalCharsMessage('Author names', uniqueIllegalChars(found)));
          $scope._presetAuthorIllegalCharJustRemoved = true;
        }

        return sanitized;
      }

      function validatePresetNameForSave(value) {
        const name = String(value == null ? '' : value).trim();

        if (!name) {
          return 'Type a preset name first.';
        }

        PRESET_NAME_ILLEGAL_CHARS_RE.lastIndex = 0;
        if (PRESET_NAME_ILLEGAL_CHARS_RE.test(name)) {
          PRESET_NAME_ILLEGAL_CHARS_RE.lastIndex = 0;
          return 'Preset names cannot use: < > : " / \\ | ? *';
        }

        PRESET_NAME_ILLEGAL_CHARS_RE.lastIndex = 0;

        if (name === '.' || name === '..') {
          return 'Preset name cannot be just dots.';
        }

        if (/^[.\s]+$/.test(name)) {
          return 'Preset name needs at least one normal character.';
        }

        if (/[.\s]$/.test(name)) {
          return 'Preset name cannot end with a space or dot.';
        }

        if (PRESET_NAME_RESERVED_RE.test(name)) {
          return 'Preset name cannot use a reserved Windows name like CON, PRN, AUX, NUL, COM1, or LPT1.';
        }

        return '';
      }


      function validatePresetAuthorForSave(value) {
        const author = String(value == null ? '' : value).trim();

        if (!author) {
          return '';
        }

        PRESET_AUTHOR_ILLEGAL_CHARS_RE.lastIndex = 0;
        if (PRESET_AUTHOR_ILLEGAL_CHARS_RE.test(author)) {
          PRESET_AUTHOR_ILLEGAL_CHARS_RE.lastIndex = 0;
          return 'Author names cannot use: < > : " / \\ | ? *';
        }

        PRESET_AUTHOR_ILLEGAL_CHARS_RE.lastIndex = 0;

        return '';
      }

      function inferType(value) {
        if (typeof value === 'boolean') {
          return 'switch';
        }

        if (typeof value === 'number') {
          return 'number';
        }

        return 'text';
      }

      function normalizeTable(table) {
        return table && typeof table === 'object' ? table : {};
      }

      function coerceValueForSetting(value, setting) {
        const type = $scope.getSettingType(setting);

        if (type === 'switch') {
          return value === true || value === 'true' || value === 1 || value === '1';
        }

        if (type === 'number') {
          const n = Number(value);
          const fallback = Number(setting && setting.default);
          let out = Number.isFinite(n)
            ? n
            : (Number.isFinite(fallback) ? fallback : 0);

          const min = Number(setting && setting.range && setting.range.min);
          const max = Number(setting && setting.range && setting.range.max);

          if (Number.isFinite(min)) {
            out = Math.max(min, out);
          }

          if (Number.isFinite(max)) {
            out = Math.min(max, out);
          }

          return out;
        }

        return value == null ? '' : String(value);
      }


      function splitTagsText(text) {
        return String(text == null ? '' : text)
          .split(',')
          .map(function (tag) { return tag.trim(); })
          .filter(Boolean);
      }

      function clearSelectedSetting() {
        $scope.selectedKey = null;
        $scope.selectedSetting = null;
        $scope.workingValue = null;
        $scope.workingNumberValue = 0;
        $scope.workingSwitchValue = false;
        $scope.workingTextValue = '';
        $scope.detailCardsAnimating = false;
      }

      function syncWorkingModelsForSetting(setting) {
        if (!setting) {
          clearSelectedSetting();
          return;
        }

        $scope.workingValue = coerceValueForSetting($scope.workingValue, setting);

        const type = $scope.getSettingType(setting);

        if (type === 'number') {
          const n = Number($scope.workingValue);
          $scope.workingNumberValue = Number.isFinite(n) ? n : 0;
          return;
        }

        if (type === 'switch') {
          $scope.workingSwitchValue =
            $scope.workingValue === true ||
            $scope.workingValue === 'true' ||
            $scope.workingValue === 1 ||
            $scope.workingValue === '1';
          return;
        }

        $scope.workingTextValue = $scope.workingValue == null ? '' : String($scope.workingValue);
      }

      function commitWorkingModelForSetting(setting) {
        if (!setting) {
          return null;
        }

        const type = $scope.getSettingType(setting);

        if (type === 'number') {
          const n = Number($scope.workingNumberValue);
          $scope.workingValue = Number.isFinite(n) ? n : 0;
        } else if (type === 'switch') {
          $scope.workingValue = $scope.workingSwitchValue === true;
        } else {
          $scope.workingValue = $scope.workingTextValue == null ? '' : String($scope.workingTextValue);
        }

        return $scope.workingValue;
      }


      function writeWorkingModelForSetting(setting, value) {
        if (!setting) {
          return null;
        }

        const coercedValue = coerceValueForSetting(value, setting);
        const type = $scope.getSettingType(setting);

        $scope.workingValue = coercedValue;

        if (type === 'number') {
          $scope.workingNumberValue = coercedValue;
        } else if (type === 'switch') {
          $scope.workingSwitchValue = coercedValue === true;
        } else {
          $scope.workingTextValue = coercedValue == null ? '' : String(coercedValue);
        }

        return coercedValue;
      }

      function valuesEqualForHistory(a, b, setting) {
        const type = $scope.getSettingType(setting);

        if (type === 'number') {
          const na = Number(a);
          const nb = Number(b);
          return Number.isFinite(na) && Number.isFinite(nb) && Math.abs(na - nb) < 0.0000001;
        }

        if (type === 'switch') {
          return coerceValueForSetting(a, setting) === coerceValueForSetting(b, setting);
        }

        return String(a == null ? '' : a) === String(b == null ? '' : b);
      }

      function getStoredValueForSetting(setting) {
        if (!setting) {
          return null;
        }

        if ($scope.values && Object.prototype.hasOwnProperty.call($scope.values, setting.key)) {
          return coerceValueForSetting($scope.values[setting.key], setting);
        }

        return coerceValueForSetting(setting.default, setting);
      }

      function formatHistoryValue(value, setting) {
        const type = $scope.getSettingType(setting);

        if (type === 'switch') {
          return coerceValueForSetting(value, setting) ? 'Enabled' : 'Disabled';
        }

        if (type === 'number') {
          const n = Number(value);
          return Number.isFinite(n) ? String(Math.round(n * 1000) / 1000) : String(value);
        }

        return String(value == null ? '' : value);
      }

      function describeHistoryAction(action) {
        if (!action) {
          return 'Nothing to undo.';
        }

        if (action.type === 'bulk' || Array.isArray(action.changes)) {
          const count = Array.isArray(action.changes) ? action.changes.length : 0;
          const name = action.presetName || action.title || 'Preset load';
          return String(name) + ': ' + count + ' setting' + (count === 1 ? '' : 's');
        }

        const setting = findSettingByKey(action.key) || action.settingSnapshot || null;
        const title = action.title || (setting && setting.title) || action.key;

        return title + ': '
          + formatHistoryValue(action.oldValue, setting || { settingType: action.settingType })
          + ' → '
          + formatHistoryValue(action.newValue, setting || { settingType: action.settingType });
      }

      function recordSettingHistory(setting, oldValue, newValue, sourceLabel) {
        if (!setting || valuesEqualForHistory(oldValue, newValue, setting)) {
          return;
        }

        const now = Date.now ? Date.now() : new Date().getTime();
        const coalescible = sourceLabel === 'number' || sourceLabel === 'slider';
        const last = $scope.undoStack.length > 0
          ? $scope.undoStack[$scope.undoStack.length - 1]
          : null;

        if (coalescible
          && last
          && last.key === setting.key
          && last.sourceLabel === sourceLabel
          && now - last.touchedAt <= UNDO_SLIDER_COALESCE_MS) {
          last.newValue = coerceValueForSetting(newValue, setting);
          last.touchedAt = now;
          last.description = describeHistoryAction(last);
          $scope.redoStack.length = 0;
          saveUiStateSoon();
          return;
        }

        const action = {
          key: setting.key,
          title: setting.title || $scope.prettyTitle(setting.key),
          settingType: $scope.getSettingType(setting),
          sourceLabel: sourceLabel || 'change',
          oldValue: coerceValueForSetting(oldValue, setting),
          newValue: coerceValueForSetting(newValue, setting),
          createdAt: now,
          touchedAt: now,
          settingSnapshot: {
            key: setting.key,
            title: setting.title,
            settingType: $scope.getSettingType(setting),
            default: setting.default,
            category: setting.category || '',
          }
        };

        action.description = describeHistoryAction(action);
        $scope.undoStack.push(action);

        if ($scope.undoStack.length > UNDO_STACK_LIMIT) {
          $scope.undoStack.shift();
        }

        $scope.redoStack.length = 0;
        saveUiStateSoon();
      }

      function recordPresetLoadHistory(preset, oldValues, newValues) {
        if (!newValues || typeof newValues !== 'object') {
          return;
        }

        const changes = [];

        ($scope.settingsList || []).forEach(function (setting) {
          if (!setting || !setting.key || !Object.prototype.hasOwnProperty.call(newValues, setting.key)) {
            return;
          }

          const oldValue = Object.prototype.hasOwnProperty.call(oldValues || {}, setting.key)
            ? oldValues[setting.key]
            : setting.default;
          const newValue = newValues[setting.key];

          if (valuesEqualForHistory(oldValue, newValue, setting)) {
            return;
          }

          changes.push({
            key: setting.key,
            title: setting.title || $scope.prettyTitle(setting.key),
            settingType: $scope.getSettingType(setting),
            oldValue: coerceValueForSetting(oldValue, setting),
            newValue: coerceValueForSetting(newValue, setting),
            settingSnapshot: {
              key: setting.key,
              title: setting.title,
              settingType: $scope.getSettingType(setting),
              default: setting.default,
              category: setting.category || '',
            }
          });
        });

        if (changes.length <= 0) {
          return;
        }

        const now = Date.now ? Date.now() : new Date().getTime();
        const action = {
          type: 'bulk',
          title: 'Preset load',
          sourceLabel: 'preset',
          presetName: String((preset && preset.name) || 'Preset load'),
          presetSource: String((preset && preset.source) || ''),
          presetFileName: String((preset && preset.fileName) || ''),
          changes: changes,
          createdAt: now,
          touchedAt: now
        };

        action.description = describeHistoryAction(action);
        $scope.undoStack.push(action);

        if ($scope.undoStack.length > UNDO_STACK_LIMIT) {
          $scope.undoStack.shift();
        }

        $scope.redoStack.length = 0;
        saveUiStateSoon();
      }

      function forceNumberControlsToValue(setting, value) {
        if (!setting || $scope.getSettingType(setting) !== 'number') {
          return;
        }

        const n = Number(value);
        const safeValue = Number.isFinite(n) ? n : 0;

        $scope.workingNumberValue = safeValue;

        $timeout(function () {
          $scope.$broadcast('elx-number-control-sync', {
            key: setting.key,
            value: safeValue
          });
        }, 0);
      }

      function forceSwitchControlsToValue(setting, value) {
        if (!setting || $scope.getSettingType(setting) !== 'switch') {
          return;
        }

        const checked =
          value === true ||
          value === 'true' ||
          value === 1 ||
          value === '1';

        $scope.workingSwitchValue = checked;

        $timeout(function () {
          $scope.$broadcast('elx-switch-control-sync', {
            key: setting.key,
            value: checked
          });
        }, 0);
      }

      function forceTextControlsToValue(setting, value) {
        if (!setting || $scope.getSettingType(setting) !== 'text') {
          return;
        }

        const textValue = value == null ? '' : String(value);

        $scope.workingTextValue = textValue;

        $timeout(function () {
          $scope.$broadcast('elx-text-control-sync', {
            key: setting.key,
            value: textValue
          });
        }, 0);
      }

      function forceControlsToValue(setting, value) {
        forceNumberControlsToValue(setting, value);
        forceSwitchControlsToValue(setting, value);
        forceTextControlsToValue(setting, value);
      }

      function categoryIncludesSetting(category, setting) {
        if (!setting) {
          return false;
        }

        if (category === 'All') {
          return true;
        }

        if (category === 'Uncategorized') {
          return !setting.category;
        }


        return setting.category === category;
      }

      function settingMatchesCurrentView(setting) {
        return !!setting
          && $scope.matchesFilters(setting)
          && categoryIncludesSetting($scope.selectedCategory, setting);
      }

      function getHistoryNavigationSetting(action) {
        if (!action) {
          return null;
        }

        if (action.type === 'bulk' || Array.isArray(action.changes)) {
          const changes = Array.isArray(action.changes) ? action.changes : [];

          if ($scope.selectedKey) {
            const selectedChange = changes.find(function (change) {
              return change && change.key === $scope.selectedKey && findSettingByKey(change.key);
            });

            if (selectedChange) {
              return findSettingByKey(selectedChange.key);
            }
          }

          for (let i = 0; i < changes.length; i++) {
            if (!changes[i] || !changes[i].key) {
              continue;
            }

            const setting = findSettingByKey(changes[i].key);
            if (setting) {
              return setting;
            }
          }

          return null;
        }

        return findSettingByKey(action.key);
      }

      function scrollSelectedSettingIntoViewSoon() {
        function scrollNow() {
          const scrollEl = document.querySelector('.elx-settings-scroll');
          const activeEl = document.querySelector('.elx-settings-scroll .elx-setting-button-active');

          if (!scrollEl || !activeEl) {
            return;
          }

          if (activeEl.scrollIntoView) {
            try {
              activeEl.scrollIntoView({ block: 'center', inline: 'nearest' });
              return;
            } catch (err) {
              // Older CEF builds may not support the options object.
            }
          }

          const targetTop = activeEl.offsetTop - Math.max((scrollEl.clientHeight - activeEl.offsetHeight) * 0.5, 0);
          scrollEl.scrollTop = Math.max(targetTop, 0);
        }

        $timeout(scrollNow, 0);
        $timeout(scrollNow, 90);
        $timeout(scrollNow, 240);
      }

      function navigateToHistorySetting(action) {
        const setting = getHistoryNavigationSetting(action);

        if (!setting) {
          return;
        }

        let filtersChanged = false;

        if (!settingMatchesCurrentView(setting)) {
          const oldSearch = String($scope.searchText || '').trim();

          if (oldSearch && !$scope.matchesFilters(setting)) {
            $scope.searchText = '';
            filtersChanged = true;
          }
        }

        let categoryChanged = false;

        if (!categoryIncludesSetting($scope.selectedCategory, setting) || !$scope.matchesFilters(setting)) {
          const targetCategory = setting.category || 'Uncategorized';
          categoryChanged = $scope.selectedCategory !== targetCategory;
          $scope.selectedCategory = targetCategory;
        }

        if (filtersChanged || categoryChanged) {
          syncAnimatedLists(false);
        }

        const alreadySelected = $scope.selectedKey === setting.key;
        $scope.selectSetting(setting.key);

        if (!alreadySelected || filtersChanged || categoryChanged) {
          scrollSelectedSettingIntoViewSoon();
        }
      }

      function applyHistoryAction(action, mode) {
        if (!action) {
          return;
        }

        if (action.type === 'bulk' || Array.isArray(action.changes)) {
          const changes = Array.isArray(action.changes) ? action.changes : [];

          changes.forEach(function (change) {
            const setting = findSettingByKey(change.key);

            if (!setting) {
              return;
            }

            const value = mode === 'redo' ? change.newValue : change.oldValue;
            commitSettingValueNow(setting, value, mode, { skipHistory: true });
          });

          // Preset loads are recorded as one bulk history action, but undo/redoing
          // them can touch a lot of settings at once. Do not auto-navigate for those,
          // otherwise the UI jumps away from whatever the user is inspecting.
          $scope.statusText = (mode === 'redo' ? 'Redid ' : 'Undid ') + describeHistoryAction(action) + '.';
          return;
        }

        const setting = findSettingByKey(action.key);

        if (!setting) {
          $scope.statusText = 'Could not find setting for ' + action.key + '.';
          return;
        }

        const value = mode === 'redo' ? action.newValue : action.oldValue;
        commitSettingValueNow(setting, value, mode, { skipHistory: true });
        navigateToHistorySetting(action);
        $scope.statusText = (mode === 'redo' ? 'Redid ' : 'Undid ') + describeHistoryAction(action) + '.';
      }

      function findSettingByKey(key) {
        if (!key) {
          return null;
        }

        return ($scope.settingsList || []).find(function (setting) {
          return setting && setting.key === key;
        }) || null;
      }

      function commitSettingValueNow(settingOrKey, value, sourceLabel, options) {
        const setting = typeof settingOrKey === 'string'
          ? findSettingByKey(settingOrKey)
          : settingOrKey;

        if (!setting) {
          return;
        }

        options = options || {};

        const oldValue = getStoredValueForSetting(setting);
        const coercedValue = coerceValueForSetting(value, setting);
        const commitId = ++settingCommitSequence;

        settingCommitSequenceByKey[setting.key] = commitId;

        if (options.skipHistory !== true) {
          recordSettingHistory(setting, oldValue, coercedValue, sourceLabel);
        }

        $scope.values[setting.key] = coercedValue;
        $scope.dirtyByKey[setting.key] = false;
        $scope.statusText = 'Applying ' + setting.title + '...';

        if ($scope.selectedKey === setting.key) {
          writeWorkingModelForSetting(setting, coercedValue);
          forceControlsToValue(setting, coercedValue);
        }

        const cmd = 'extensions.ellexiumOrbitCommands.setSetting('
          + luaQuote(setting.key)
          + ', '
          + luaValue(coercedValue, setting)
          + ')';

        engineLua(cmd, function () {
          if (settingCommitSequenceByKey[setting.key] !== commitId) {
            return;
          }

          $scope.values[setting.key] = coercedValue;
          $scope.dirtyByKey[setting.key] = false;

          if ($scope.selectedKey === setting.key) {
            writeWorkingModelForSetting(setting, coercedValue);
            forceControlsToValue(setting, coercedValue);
          }

          $scope.statusText = 'Applied ' + setting.title + '.';
        });
      }

      function luaValue(value, setting) {
        const type = $scope.getSettingType(setting);

        if (type === 'switch') {
          return value === true || value === 'true' || value === 1 || value === '1'
            ? 'true'
            : 'false';
        }

        if (type === 'number') {
          const n = Number(value);
          return Number.isFinite(n) ? String(n) : '0';
        }

        return luaQuote(value);
      }

      function normalizeSetting(key, def) {
        def = def || {};

        return {
          key: key,
          title: def.title || $scope.prettyTitle(key),
          description: def.description || '',
          category: def.category || 'Uncategorized',
          settingType: def.settingType || inferType(def.default),
          default: def.default,
          range: def.range || null,
          tags: Array.isArray(def.tags) ? def.tags : []
        };
      }

      function hydrateSelectedSettingFromKey(key) {
        const setting = findSettingByKey(key);

        if (!setting) {
          return false;
        }

        $scope.selectedKey = setting.key;
        $scope.selectedSetting = setting;
        $scope.workingValue = coerceValueForSetting($scope.getCurrentValue(setting.key), setting);
        syncWorkingModelsForSetting(setting);
        forceControlsToValue(setting, $scope.workingValue);
        return true;
      }

      function applyPendingSelectionRestore() {
        if (!pendingSelectionRestore) {
          restoringInitialSelection = false;
          return true;
        }

        // Angular watchers can fire before the engine metadata has arrived. Do not
        // consume the saved selection against an empty settingsList, or we will
        // immediately overwrite localStorage with selectedKey=null.
        if (settingsListReady !== true || !$scope.settingsList || $scope.settingsList.length <= 0) {
          return false;
        }

        if (pendingSelectionRestore.category) {
          $scope.selectedCategory = pendingSelectionRestore.category;
        }

        if (pendingSelectionRestore.key) {
          const restored = hydrateSelectedSettingFromKey(pendingSelectionRestore.key);

          if (restored !== true) {
            // Keep the pending key alive. A category/filter refresh can make
            // the row appear a tick later, and this is still safer than clearing it.
            return false;
          }
        }

        pendingSelectionRestore = null;
        restoringInitialSelection = false;
        return true;
      }

      function rebuildSettingsList() {
        const defs = normalizeTable($scope.definitions);
        const list = Object.keys(defs).map(function (key) {
          return normalizeSetting(key, defs[key]);
        });

        list.sort(function (a, b) {
          if ($scope.sortMode === 'key') {
            return a.key.localeCompare(b.key);
          }

          if ($scope.sortMode === 'title') {
            return (a.title || '').localeCompare(b.title || '');
          }

          const ac = $scope.categories.indexOf(a.category);
          const bc = $scope.categories.indexOf(b.category);

          if (ac !== bc) {
            return ac - bc;
          }

          return (a.title || '').localeCompare(b.title || '');
        });

        $scope.settingsList = list;

        const categorySet = {};
        DEFAULT_CATEGORIES.forEach(function (c) {
          categorySet[c] = true;
        });

        list.forEach(function (s) {
          categorySet[s.category || 'Uncategorized'] = true;
        });

        const extra = Object.keys(categorySet)
          .filter(function (c) {
            return DEFAULT_CATEGORIES.indexOf(c) < 0;
          })
          .sort();

        $scope.categories = DEFAULT_CATEGORIES.concat(extra);
        if ($scope.categories.indexOf($scope.selectedCategory) < 0) {
          $scope.selectedCategory = 'All';
          if (pendingSelectionRestore) pendingSelectionRestore.category = 'All';
        }
        settingsListReady = list.length > 0;

        if (settingsListReady !== true) {
          // This can happen during initial Angular watcher passes, before the Lua
          // settings callback returns. Leave pendingSelectionRestore untouched.
          return;
        }

        if (pendingSelectionRestore) {
          applyPendingSelectionRestore();
        } else if ($scope.selectedKey) {
          const current = list.find(function (s) {
            return s.key === $scope.selectedKey;
          });

          if (current) {
            $scope.selectedSetting = current;
            $scope.workingValue = coerceValueForSetting($scope.getCurrentValue(current.key), current);
            syncWorkingModelsForSetting(current);
            forceControlsToValue(current, $scope.workingValue);
          } else if (settingsMetadataLoaded === true) {
            clearSelectedSetting();
          }
        } else if (!restoringInitialSelection && settingsMetadataLoaded === true) {
          clearSelectedSetting();
        }
      }

      function loadDefinitions() {
        engineLua('extensions.ellexiumOrbitCommands.getSettingMetadataAll()', function (meta) {
          $scope.definitions = normalizeTable(meta);
          settingsMetadataLoaded = true;
          rebuildSettingsList();
          $scope.statusText = 'Loaded setting metadata.';
          restoreScrollPositionsSoon(pendingScrollRestore, 30);
        });
      }

      function loadValues() {
        engineLua('extensions.ellexiumOrbitCommands.getSettingValues()', function (values) {
          $scope.values = normalizeTable(values);

          if ($scope.selectedSetting) {
            $scope.workingValue = coerceValueForSetting(
              $scope.getCurrentValue($scope.selectedSetting.key),
              $scope.selectedSetting
            );
            syncWorkingModelsForSetting($scope.selectedSetting);
            forceControlsToValue($scope.selectedSetting, $scope.workingValue);
          }

          $scope.statusText = 'Loaded current setting values.';
        });
      }


      $scope.refreshAll = function () {
        $scope.statusText = 'Refreshing from Lua...';
        loadDefinitions();
        loadValues();
        loadPresets(false);
        restoreScrollPositionsSoon(pendingScrollRestore || readScrollPositions(), 60);
        saveUiStateSoon();
      };



      function normalizePresetRecord(raw) {
        raw = raw || {};
        const warnings = Array.isArray(raw.warnings) ? raw.warnings : [];
        const errors = Array.isArray(raw.errors) ? raw.errors : [];
        const name = String(raw.name || raw.fileName || 'Preset');

        return Object.assign({}, raw, {
          source: String(raw.source || 'custom'),
          fileName: String(raw.fileName || ''),
          path: String(raw.path || ''),
          name: name,
          displayName: name,
          duplicateName: false,
          description: String(raw.description || ''),
          status: String(raw.status || (raw.valid === false ? 'invalid' : 'valid')),
          valid: raw.valid !== false,
          canDelete: raw.canDelete === true,
          message: String(raw.message || ''),
          warnings: warnings,
          errors: errors,
          settingCount: Number(raw.settingCount) || 0,
          warningCount: Number(raw.warningCount) || warnings.length || 0,
          errorCount: Number(raw.errorCount) || errors.length || 0
        });
      }

      function decorateDuplicatePresetNames(presets) {
        const counts = {};

        (presets || []).forEach(function (preset) {
          const key = String(preset && preset.name || '').trim().toLowerCase();
          if (!key) {
            return;
          }
          counts[key] = (counts[key] || 0) + 1;
        });

        (presets || []).forEach(function (preset) {
          if (!preset) {
            return;
          }

          const originalName = String(preset.name || preset.fileName || 'Preset');
          const key = originalName.trim().toLowerCase();
          const fileName = String(preset.fileName || preset.path || 'unknown file');

          preset.duplicateName = counts[key] > 1;
          preset.displayName = preset.duplicateName
            ? originalName + ' [' + fileName + ']'
            : originalName;
        });

        return presets;
      }

      function normalizePresetList(result) {
        const builtin = Array.isArray(result && result.builtin) ? result.builtin : [];
        const custom = Array.isArray(result && result.custom) ? result.custom : [];
        const builtinRecords = builtin.map(normalizePresetRecord);
        const customRecords = custom.map(normalizePresetRecord);

        decorateDuplicatePresetNames(builtinRecords.concat(customRecords));

        $scope.presetBuiltin = builtinRecords;
        $scope.presetCustom = customRecords;

        const lastAuthor = String(result && result.preferences && result.preferences.lastAuthor || '').trim();
        if (lastAuthor && ($scope.presetSaveOpen !== true || !String($scope.presetAuthor || '').trim())) {
          $scope.presetAuthor = lastAuthor;
        }
      }

      function loadPresets(updateStatus) {
        engineLua('extensions.ellexiumOrbitCommands.listPresets()', function (result) {
          if (!result || result.ok !== true) {
            if (updateStatus === true) {
              $scope.presetStatus = 'Could not load presets.';
            }
            return;
          }

          normalizePresetList(result);

          if (updateStatus === true) {
            $scope.presetStatus = 'Loaded '
              + ($scope.presetBuiltin.length + $scope.presetCustom.length)
              + ' preset(s).';
          }
        });
      }

      function updatePresetDropupPosition(anchorElement) {
        const anchor = anchorElement || document.querySelector('.elx-preset-load-button');

        if (!anchor || !anchor.getBoundingClientRect) {
          $scope.presetDropupStyle = {};
          return;
        }

        const rect = anchor.getBoundingClientRect();
        const viewportWidth = window.innerWidth || document.documentElement.clientWidth || 1280;
        const panelWidth = 360;
        const margin = 10;
        const left = Math.max(margin, Math.min(rect.left, viewportWidth - panelWidth - margin));
        const top = Math.max(margin, rect.bottom + 8);

        $scope.presetDropupStyle = {
          left: Math.round(left) + 'px',
          top: Math.round(top) + 'px'
        };
      }

      function updatePresetDropupPositionSoon(anchorElement) {
        $timeout(function () {
          if ($scope.presetListOpen === true || $scope.presetSaveOpen === true) {
            updatePresetDropupPosition(anchorElement);
          }
        }, 0);
      }

      function presetTooltip(preset) {
        if (!preset) {
          return '';
        }

        const lines = [];
        if (preset.message) {
          lines.push(preset.message);
        }
        if (preset.settingCount) {
          lines.push(String(preset.settingCount) + ' setting override(s).');
        }
        if (preset.warnings && preset.warnings.length) {
          lines.push(preset.warnings.slice(0, 4).join('\n'));
        }
        if (preset.errors && preset.errors.length) {
          lines.push(preset.errors.slice(0, 4).join('\n'));
        }

        return lines.join('\n');
      }

      $scope.getPresetTooltip = presetTooltip;

      $scope.isFloatingPanelOpen = function () {
        return $scope.presetListOpen === true
          || $scope.presetSaveOpen === true
;
      };

      $scope.closeFloatingPanels = function () {
        $scope.presetListOpen = false;
        $scope.presetSaveOpen = false;
        saveUiStateSoon(0);
      };

      $scope.togglePresetList = function ($event) {
        if ($event && $event.stopPropagation) {
          $event.stopPropagation();
        }
        $scope.presetSaveOpen = false;
        $scope.presetListOpen = !$scope.presetListOpen;

        if ($scope.presetListOpen) {
          updatePresetDropupPosition($event && $event.currentTarget);
          loadPresets(false);
          updatePresetDropupPositionSoon($event && $event.currentTarget);
        }

        saveUiStateSoon(0);
      };

      $scope.onPresetNameChanged = function () {
        $scope._presetNameIllegalCharJustRemoved = false;
        const before = String($scope.presetName == null ? '' : $scope.presetName);
        const after = sanitizePresetNameInput(before);

        if (after !== before) {
          $scope.presetName = after;
        }

        if (!after.trim()) {
          saveUiStateSoon(0);
          return;
        }

        const validationMessage = validatePresetNameForSave(after);
        if (validationMessage && validationMessage !== 'Type a preset name first.') {
          $scope.presetStatus = validationMessage;
        } else if ($scope._presetNameIllegalCharJustRemoved !== true
            && $scope.presetStatus === $scope.presetNameInvalidReason) {
          $scope.presetStatus = '';
        }

        saveUiStateSoon(0);
      };

      $scope.onPresetAuthorChanged = function () {
        $scope._presetAuthorIllegalCharJustRemoved = false;
        const before = String($scope.presetAuthor == null ? '' : $scope.presetAuthor);
        const after = sanitizePresetAuthorInput(before);

        if (after !== before) {
          $scope.presetAuthor = after;
        }

        const validationMessage = validatePresetAuthorForSave(after);
        if (validationMessage) {
          $scope.presetStatus = validationMessage;
        } else if ($scope._presetAuthorIllegalCharJustRemoved !== true
            && $scope.presetStatus === $scope.presetAuthorInvalidReason) {
          $scope.presetStatus = '';
        }

        saveUiStateSoon(0);
      };

      $scope.openSavePresetPanel = function ($event) {
        if ($event && $event.stopPropagation) {
          $event.stopPropagation();
        }
        $scope.presetListOpen = false;
        $scope.presetSaveOpen = true;
        $scope.presetStatus = '';
        updatePresetDropupPosition($event && $event.currentTarget);
        updatePresetDropupPositionSoon($event && $event.currentTarget);
        saveUiStateSoon(0);
      };

      $scope.cancelSavePreset = function () {
        $scope.presetSaveOpen = false;
        $scope.presetName = '';
        saveUiStateSoon(0);
      };

      $scope.savePreset = function () {
        $scope._presetNameIllegalCharJustRemoved = false;
        $scope._presetAuthorIllegalCharJustRemoved = false;

        const cleanName = sanitizePresetNameInput($scope.presetName);
        const cleanAuthor = sanitizePresetAuthorInput($scope.presetAuthor);

        if (cleanName !== $scope.presetName) {
          $scope.presetName = cleanName;
        }

        if (cleanAuthor !== $scope.presetAuthor) {
          $scope.presetAuthor = cleanAuthor;
        }

        if ($scope._presetNameIllegalCharJustRemoved === true
            || $scope._presetAuthorIllegalCharJustRemoved === true) {
          saveUiStateSoon(0);
          return;
        }

        const name = String(cleanName || '').trim();
        const author = String(cleanAuthor || '').trim();
        const validationMessage = validatePresetNameForSave(name);

        if (validationMessage) {
          $scope.presetStatus = validationMessage;
          flashPresetNameInvalid(validationMessage);
          return;
        }

        const authorValidationMessage = validatePresetAuthorForSave(author);

        if (authorValidationMessage) {
          $scope.presetStatus = authorValidationMessage;
          flashPresetAuthorInvalid(authorValidationMessage);
          return;
        }

        $scope.presetStatus = 'Saving preset...';


        engineLua('extensions.ellexiumOrbitCommands.savePreset(' + luaQuote(name) + ', ' + luaQuote(author) + ')', function (result) {
          if (!result || result.ok !== true) {
            $scope.presetStatus = 'Save failed: ' + String(result && result.error ? result.error : 'unknown error');
            return;
          }

          if (result.list) {
            normalizePresetList(result.list);
          } else {
            loadPresets(false);
          }

          if (result.preferences && result.preferences.lastAuthor) {
            $scope.presetAuthor = String(result.preferences.lastAuthor);
          } else if (result.author) {
            $scope.presetAuthor = String(result.author);
          }

          $scope.presetStatus = 'Saved preset: ' + String(result.name || name) + '.';
          $scope.presetName = '';
          $scope.presetSaveOpen = false;
          $scope.presetListOpen = true;
          updatePresetDropupPositionSoon();
          saveUiStateSoon(0);
        });
      };

      $scope.loadPreset = function (preset, $event) {
        if ($event && $event.stopPropagation) {
          $event.stopPropagation();
        }

        if (!preset || !preset.fileName) {
          return;
        }

        if (preset.valid === false || preset.status === 'invalid') {
          $scope.presetStatus = 'Cannot load preset: ' + (preset.message || 'invalid preset file.');
          return;
        }

        $scope.presetStatus = 'Loading preset: ' + preset.name + '...';
        const presetLoadOldValues = normalizeTable($scope.values || {});

        engineLua(
          'extensions.ellexiumOrbitCommands.loadPreset(' + luaQuote(preset.source) + ', ' + luaQuote(preset.fileName) + ')',
          function (result) {
            if (!result || result.ok !== true) {
              $scope.presetStatus = 'Load failed: ' + String(result && result.error ? result.error : 'unknown error');
              return;
            }

            let presetLoadHadResolvedValues = false;

            if (result.resolvedSettings && typeof result.resolvedSettings === 'object') {
              const presetLoadNewValues = normalizeTable(result.resolvedSettings);
              recordPresetLoadHistory(preset, presetLoadOldValues, presetLoadNewValues);
              $scope.values = presetLoadNewValues;
              presetLoadHadResolvedValues = true;

              if ($scope.selectedSetting) {
                $scope.workingValue = coerceValueForSetting(
                  $scope.getCurrentValue($scope.selectedSetting.key),
                  $scope.selectedSetting
                );
                syncWorkingModelsForSetting($scope.selectedSetting);
                forceControlsToValue($scope.selectedSetting, $scope.workingValue);
              }
            }

            if (presetLoadHadResolvedValues !== true) {
              loadValues();
            }

            syncAnimatedLists(false);

            $scope.presetStatus = 'Loaded preset: ' + String(result.name || preset.name) + '.';
            $scope.statusText = 'Loaded preset: ' + String(result.name || preset.name) + '. Defaults filled from settings.lua.';
            $scope.closeFloatingPanels();
          }
        );
      };

      $scope.deletePreset = function (preset, $event) {
        if ($event && $event.stopPropagation) {
          $event.stopPropagation();
        }

        if (!preset || !preset.fileName || preset.canDelete !== true) {
          return;
        }

        $scope.presetStatus = 'Deleting preset: ' + preset.name + '...';

        engineLua('extensions.ellexiumOrbitCommands.deletePreset(' + luaQuote(preset.fileName) + ')', function (result) {
          if (!result || result.ok !== true) {
            $scope.presetStatus = 'Delete failed: ' + String(result && result.error ? result.error : 'unknown error');
            return;
          }

          if (result.list) {
            normalizePresetList(result.list);
          } else {
            loadPresets(false);
          }

          $scope.presetStatus = 'Deleted preset.';
          updatePresetDropupPositionSoon();
          saveUiStateSoon(0);
        });
      };

      $scope.prettyTitle = function (key) {
        let s = String(key || '').replace(/^ellexiumOrbit/, '');

        s = s
          .replace(/([a-z])([A-Z])/g, '$1 $2')
          .replace(/([A-Z])([A-Z][a-z])/g, '$1 $2')
          .replace(/(\d+)/g, ' $1 ')
          .replace(/\s+/g, ' ')
          .trim();

        return s ? s.charAt(0).toUpperCase() + s.slice(1) : key;
      };

      $scope.getSettingType = function (setting) {
        return setting ? (setting.settingType || inferType(setting.default)) : 'text';
      };

      $scope.formatSettingValue = function (value, setting) {
        const type = $scope.getSettingType(setting);

        if (type === 'switch') {
          return (value === true || value === 'true' || value === 1 || value === '1')
            ? 'Enabled'
            : 'Disabled';
        }

        if (value === undefined || value === null || value === '') {
          return 'Default';
        }

        if (type === 'number') {
          const n = Number(value);

          if (!Number.isFinite(n)) {
            return String(value);
          }

          return String(Math.round(n * 1000) / 1000);
        }

        return String(value);
      };

      $scope.getCurrentValue = function (key) {
        if (!$scope.values || !Object.prototype.hasOwnProperty.call($scope.values, key)) {
          const def = $scope.definitions && $scope.definitions[key];
          return def ? def.default : '';
        }

        return $scope.values[key];
      };

      $scope.getRangeMin = function (setting) {
        const n = Number(setting && setting.range && setting.range.min);
        return Number.isFinite(n) ? n : 0;
      };

      $scope.getRangeMax = function (setting) {
        if (!setting || !setting.range) {
          const c = Number(setting && setting.default);
          return Number.isFinite(c) ? Math.max(1, c * 2) : 1;
        }

        const n = Number(setting.range.max);
        return Number.isFinite(n) ? n : 1;
      };

      $scope.getRangeStep = function (setting) {
        const n = Number(setting && setting.range && setting.range.step);
        return Number.isFinite(n) && n > 0 ? n : 0.1;
      };

      $scope.isChanged = function (key) {
        return ($scope.dirtyByKey && $scope.dirtyByKey[key] === true)
;
      };

      function isSettingValueDifferentFromDefault(setting) {
        if (!setting || !setting.key) {
          return false;
        }

        const currentValue = $scope.getCurrentValue(setting.key);
        const defaultValue = setting.default;

        return !valuesEqualForHistory(currentValue, defaultValue, setting);
      }

      $scope.isValueDefaultOverride = function (settingOrKey) {
        const setting = typeof settingOrKey === 'string'
          ? findSettingByKey(settingOrKey)
          : settingOrKey;

        return isSettingValueDifferentFromDefault(setting);
      };

      $scope.categoryHasDefaultOverride = function (categoryName) {
        categoryName = categoryName || 'All';

        const source = $scope.settingsList || [];

        return source.some(function (setting) {
          if (!setting || !setting.key) {
            return false;
          }

          if (categoryName !== 'All') {
            if (categoryName === 'Uncategorized') {
              if (setting.category) {
                return false;
              }
            } else if (setting.category !== categoryName) {
              return false;
            }
          }

          return isSettingValueDifferentFromDefault(setting);
        });
      };

      $scope.markSelectedDirty = function () {
        if (!$scope.selectedSetting) {
          return;
        }

        commitWorkingModelForSetting($scope.selectedSetting);
        commitSettingValueNow($scope.selectedSetting, $scope.workingValue, 'dirty');
      };

      $scope.onSelectedNumberChanged = function (value, settingKey) {
        const key = settingKey || ($scope.selectedSetting && $scope.selectedSetting.key);

        if (!key) {
          return;
        }

        const n = Number(value != null ? value : $scope.workingNumberValue);
        commitSettingValueNow(key, Number.isFinite(n) ? n : 0, 'number');
      };

      $scope.onSelectedSwitchChanged = function (value, settingKey) {
        const key = settingKey || ($scope.selectedSetting && $scope.selectedSetting.key);

        if (!key) {
          return;
        }

        commitSettingValueNow(key, value === true, 'switch');
      };

      $scope.onSelectedTextChanged = function (value, settingKey) {
        const key = settingKey || ($scope.selectedSetting && $scope.selectedSetting.key);

        if (!key) {
          return;
        }

        commitSettingValueNow(
          key,
          value == null ? '' : String(value),
          'text'
        );
      };


      $scope.selectCategory = function (category) {
        const categoryChanged = $scope.selectedCategory !== category;

        $scope.selectedCategory = category;

        if (categoryChanged) {
          requestManualSettingsScrollReset();
        }


        syncAnimatedLists(false);

        if (categoryChanged) {
          requestManualSettingsScrollReset();
        }

        saveUiStateNow();
      };


      $scope.selectSetting = function (key) {
        const setting = $scope.settingsList.find(function (s) {
          return s.key === key;
        });

        if (!setting) {
          return;
        }

        const changedSelection = $scope.selectedKey !== key;

        $scope.selectedKey = key;
        $scope.selectedSetting = setting;
        $scope.workingValue = coerceValueForSetting($scope.getCurrentValue(key), setting);
        syncWorkingModelsForSetting(setting);
        forceControlsToValue(setting, $scope.workingValue);

        if (changedSelection) {
          triggerDetailCardsAnimation();
        }

        saveUiStateNow();
      };

      $scope.toggleCollapsed = function () {
        updateCollapsedTitleBarWidth();
        $scope.uiCollapsed = !$scope.uiCollapsed;

        $timeout(function () {
          updateCollapsedTitleBarWidth();
          updateCategoryNameCollapseState();
        }, 0);

        saveUiStateSoon();
      };

      $scope.onSearchChanged = function () {
        syncAnimatedLists(false);
        saveUiStateSoon();
      };

      $scope.matchesFilters = function (setting) {
        if (!setting) {
          return false;
        }


        const q = String($scope.searchText || '').trim().toLowerCase();

        if (!q) {
          return true;
        }

        const hay = [
          setting.key,
          setting.title,
          setting.description,
          setting.category,
          setting.settingType,
          (setting.tags || []).join(' ')
        ].join(' ').toLowerCase();

        return hay.indexOf(q) >= 0;
      };

      function computeVisibleSettings() {

        return ($scope.settingsList || []).filter(function (setting) {
          if (!$scope.matchesFilters(setting)) {
            return false;
          }


          return categoryIncludesSetting($scope.selectedCategory, setting);
        });
      }

      function syncAnimatedVisibleSettings(instant) {
        const next = computeVisibleSettings();

        if ($scope.selectedKey
            && settingsListReady === true
            && settingsMetadataLoaded === true
            && restoringInitialSelection !== true
            && !pendingSelectionRestore) {
          const selectedStillVisible = next.some(function (setting) {
            return setting.key === $scope.selectedKey;
          });

          if (!selectedStillVisible) {
            // During startup Angular can render before the restored category/list is ready.
            // After startup, keep the previous behavior: if filters or category hide the
            // setting, clear the detail panel so the selection matches what is visible.
            clearSelectedSetting();
            saveUiStateSoon();
          }
        }
        
        const current = $scope.animatedVisibleSettings || [];
        const currentByKey = {};
        const nextKeySet = {};

        current.forEach(function (setting) {
          currentByKey[setting.key] = setting;
        });

        next.forEach(function (setting) {
          nextKeySet[setting.key] = true;
        });

        if (visibleListAnimTimer) {
          $timeout.cancel(visibleListAnimTimer);
          visibleListAnimTimer = null;
        }

        if (instant) {
          next.forEach(function (setting) {
            setting._elxListAnimState = '';
          });

          $scope.animatedVisibleSettings = next;
          restoreScrollPositionsSoon(pendingScrollRestore, 0);
          return next;
        }

        const merged = [];

        next.forEach(function (setting) {
          if (currentByKey[setting.key]) {
            setting._elxListAnimState = '';
          } else {
            setting._elxListAnimState = 'entering';
          }

          merged.push(setting);
        });

        current.forEach(function (setting) {
          if (!nextKeySet[setting.key]) {
            setting._elxListAnimState = 'leaving';
            merged.push(setting);
          }
        });

        $scope.animatedVisibleSettings = merged;

        $timeout(function () {
          ($scope.animatedVisibleSettings || []).forEach(function (setting) {
            if (setting._elxListAnimState === 'entering') {
              setting._elxListAnimState = '';
            }
          });
        }, 20);

        visibleListAnimTimer = $timeout(function () {
          $scope.animatedVisibleSettings = computeVisibleSettings();

          ($scope.animatedVisibleSettings || []).forEach(function (setting) {
            setting._elxListAnimState = '';
          });

          visibleListAnimTimer = null;
          restoreScrollPositionsSoon(pendingScrollRestore, 0);
        }, VISIBLE_LIST_ANIM_MS);

        return next;
      }

      function computeVisibleCategories() {
        return ($scope.categories || [])
          .map(function (category) {
            return {
              name: category,
              label: getCategoryDisplayName(category),
              count: computeCategoryCount(category),
              _elxListAnimState: ''
            };
          })
          .filter(function (category) {

            return category.count > 0;
          });
      }

      function ensureSelectedCategoryStillVisible(nextCategories) {
        const visibleSet = {};
        const categories = nextCategories || computeVisibleCategories();

        categories.forEach(function (category) {
          visibleSet[category.name] = true;
        });

        if (visibleSet[$scope.selectedCategory]) {
          return;
        }

        if (restoringInitialSelection === true) {
          return;
        }

        if (visibleSet.All) {
          $scope.selectedCategory = 'All';
          return;
        }

        $scope.selectedCategory = categories.length > 0 ? categories[0].name : 'All';
      }

      function syncAnimatedCategories(instant) {
        const next = computeVisibleCategories();
        const current = $scope.animatedCategories || [];
        const currentByName = {};
        const nextNameSet = {};

        current.forEach(function (category) {
          currentByName[category.name] = category;
        });

        next.forEach(function (category) {
          nextNameSet[category.name] = true;
        });

        if (categoryListAnimTimer) {
          $timeout.cancel(categoryListAnimTimer);
          categoryListAnimTimer = null;
        }

        ensureSelectedCategoryStillVisible(next);

        if (instant) {
          next.forEach(function (category) {
            category._elxListAnimState = '';
          });

          $scope.animatedCategories = next;
          restoreScrollPositionsSoon(pendingScrollRestore, 0);
          return next;
        }

        const merged = [];

        next.forEach(function (category) {
          if (currentByName[category.name]) {
            category._elxListAnimState = '';
          } else {
            category._elxListAnimState = 'entering';
          }

          merged.push(category);
        });

        current.forEach(function (category) {
          if (!nextNameSet[category.name]) {
            category._elxListAnimState = 'leaving';
            merged.push(category);
          }
        });

        $scope.animatedCategories = merged;

        $timeout(function () {
          ($scope.animatedCategories || []).forEach(function (category) {
            if (category._elxListAnimState === 'entering') {
              category._elxListAnimState = '';
            }
          });
        }, 20);

        categoryListAnimTimer = $timeout(function () {
          $scope.animatedCategories = computeVisibleCategories();

          ($scope.animatedCategories || []).forEach(function (category) {
            category._elxListAnimState = '';
          });

          ensureSelectedCategoryStillVisible($scope.animatedCategories);
          syncAnimatedVisibleSettings(true);

          categoryListAnimTimer = null;
          restoreScrollPositionsSoon(pendingScrollRestore, 0);
        }, CATEGORY_LIST_ANIM_MS);

        return next;
      }

      function syncAnimatedLists(instant) {
        syncAnimatedCategories(instant);
        syncAnimatedVisibleSettings(instant);
      }

      $scope.getVisibleSettings = function () {
        return computeVisibleSettings();
      };

      function computeCategoryCount(category) {

        return ($scope.settingsList || []).filter(function (setting) {
          if (!$scope.matchesFilters(setting)) {
            return false;
          }

          return categoryIncludesSetting(category, setting);
        }).length;
      }

      $scope.getCategoryCount = function (category) {
        return computeCategoryCount(category);
      };

      $scope.getFilteredTotalCount = function () {
        return ($scope.settingsList || []).filter($scope.matchesFilters).length + ' visible';
      };

      $scope.applySelected = function () {
        const setting = $scope.selectedSetting;

        if (!setting) {
          return;
        }

        commitWorkingModelForSetting(setting);
        commitSettingValueNow(setting, $scope.workingValue, 'apply');
      };

      $scope.setSelectedWorkingValue = function (value, settingKey) {
        const key = settingKey || ($scope.selectedSetting && $scope.selectedSetting.key);
        const setting = findSettingByKey(key);

        if (!setting) {
          return;
        }

        const coercedValue = writeWorkingModelForSetting(setting, value);

        if ($scope.selectedKey === key) {
          forceControlsToValue(setting, coercedValue);
        }

        commitSettingValueNow(setting, coercedValue, 'pill');
      };

      $scope.resetSelectedToDefault = function () {
        if (!$scope.selectedSetting) {
          return;
        }

        commitSettingValueNow($scope.selectedSetting, $scope.selectedSetting.default, 'default');
      };

      $scope.canUndo = function () {
        return $scope.undoStack.length > 0;
      };

      $scope.canRedo = function () {
        return $scope.redoStack.length > 0;
      };

      $scope.getUndoPreview = function () {
        const action = $scope.undoStack.length > 0
          ? $scope.undoStack[$scope.undoStack.length - 1]
          : null;

        return action ? ('Undo: ' + describeHistoryAction(action)) : 'Nothing to undo.';
      };

      $scope.getRedoPreview = function () {
        const action = $scope.redoStack.length > 0
          ? $scope.redoStack[$scope.redoStack.length - 1]
          : null;

        return action ? ('Redo: ' + describeHistoryAction(action)) : 'Nothing to redo.';
      };

      $scope.undoLastSettingChange = function () {
        if ($scope.undoStack.length <= 0) {
          return;
        }

        const action = $scope.undoStack.pop();
        $scope.redoStack.push(action);
        applyHistoryAction(action, 'undo');
        saveUiStateSoon();
      };

      $scope.redoLastSettingChange = function () {
        if ($scope.redoStack.length <= 0) {
          return;
        }

        const action = $scope.redoStack.pop();
        $scope.undoStack.push(action);
        applyHistoryAction(action, 'redo');
        saveUiStateSoon();
      };

      restoreUiState();
      installUiStateScrollListeners();

      categoryNameResizeInstallTimer = $timeout(function () {
        installCategoryNameCollapseWatcher();
        categoryNameResizeInstallTimer = null;
      }, 0);

      $scope.$watch('sortMode', function () {
        rebuildSettingsList();
        syncAnimatedLists(false);
        saveUiStateSoon();
      });

      $scope.$watchGroup(['collapseDescriptions'], function () {
        syncAnimatedVisibleSettings(false);
        saveUiStateSoon();
      });

      $scope.$watchGroup([
        'uiCollapsed',
        'selectedCategory',
        'selectedKey',
        'searchText',
        'presetListOpen',
        'presetSaveOpen',
        'presetName',
        'presetAuthor'
      ], function () {
        saveUiStateSoon();
      });

      $scope.$watchCollection('settingsList', function () {
        if (pendingSelectionRestore && settingsListReady === true) {
          applyPendingSelectionRestore();
        }

        syncAnimatedLists(true);
        restoreScrollPositionsSoon(pendingScrollRestore, 30);
      });

      $scope.$on('$destroy', function () {
        saveUiStateNow();

        if (presetNameFlashTimer) {
          $timeout.cancel(presetNameFlashTimer);
          presetNameFlashTimer = null;
        }

        if (uiStateSaveTimer) {
          $timeout.cancel(uiStateSaveTimer);
        }

        if (uiStateScrollSaveTimer) {
          $timeout.cancel(uiStateScrollSaveTimer);
        }

        if (uiStateScrollRestoreTimer) {
          $timeout.cancel(uiStateScrollRestoreTimer);
        }

        if (categoryNameResizeInstallTimer) {
          $timeout.cancel(categoryNameResizeInstallTimer);
          categoryNameResizeInstallTimer = null;
        }

        if (categoryNameResizeObserver) {
          categoryNameResizeObserver.disconnect();
          categoryNameResizeObserver = null;
        }

        if (categoryNameResizePollTimer) {
          window.clearInterval(categoryNameResizePollTimer);
          categoryNameResizePollTimer = null;
        }

        if (categoryNameResizeUnbinder) {
          categoryNameResizeUnbinder();
          categoryNameResizeUnbinder = null;
        }


        uiStateScrollUnbinders.forEach(function (unbind) {
          if (typeof unbind === 'function') {
            unbind();
          }
        });

        uiStateScrollUnbinders = [];
      });

      $scope.refreshAll();
    }]
  };
}])

.directive('elxNumberInput', [function () {
  return {
    restrict: 'A',
    link: function (scope, element, attrs) {
      function finiteNumber(value) {
        const n = Number(value);
        return Number.isFinite(n) ? n : 0;
      }

      function getCurrentKey() {
        return scope.selectedSetting && scope.selectedSetting.key;
      }

      function writeValue(value) {
        const n = finiteNumber(value);
        const next = String(n);

        if (element.val() !== next) {
          element.val(next);
        }

        if (element[0] && element[0].value !== next) {
          element[0].value = next;
        }
      }

      function commitValue() {
        const value = finiteNumber(element.val());
        const settingKey = getCurrentKey();

        scope.$evalAsync(function () {
          if (scope.selectedKey === settingKey) {
            scope.workingNumberValue = value;
            writeValue(value);
          }

          if (scope.onSelectedNumberChanged) {
            scope.onSelectedNumberChanged(value, settingKey);
          }
        });
      }

      const unwatch = scope.$watch(attrs.elxNumberInput, function (value) {
        writeValue(value);
      });

      const unwatchSelectedKey = scope.$watch('selectedKey', function () {
        writeValue(scope.$eval(attrs.elxNumberInput));
      });

      const unbindSync = scope.$on('elx-number-control-sync', function (_event, data) {
        if (!data || data.key !== getCurrentKey()) {
          return;
        }

        writeValue(data.value);
      });

      element.on('input change', commitValue);

      scope.$on('$destroy', function () {
        element.off('input change', commitValue);

        if (unwatch) {
          unwatch();
        }

        if (unwatchSelectedKey) {
          unwatchSelectedKey();
        }

        if (unbindSync) {
          unbindSync();
        }
      });
    }
  };
}])
.directive('elxTextInput', [function () {
  return {
    restrict: 'A',
    link: function (scope, element, attrs) {
      function getCurrentKey() {
        return scope.selectedSetting && scope.selectedSetting.key;
      }

      function writeValue(value) {
        const next = value == null ? '' : String(value);

        if (element.val() !== next) {
          element.val(next);
        }
      }

      function commitValue() {
        const value = element.val();
        const settingKey = getCurrentKey();

        scope.$evalAsync(function () {
          if (scope.selectedKey === settingKey) {
            scope.workingTextValue = value;
            writeValue(value);
          }

          if (scope.onSelectedTextChanged) {
            scope.onSelectedTextChanged(value, settingKey);
          }
        });
      }

      const unwatch = scope.$watch(attrs.elxTextInput, function (value) {
        writeValue(value);
      });

      const unwatchSelectedKey = scope.$watch('selectedKey', function () {
        writeValue(scope.$eval(attrs.elxTextInput));
      });

      const unbindSync = scope.$on('elx-text-control-sync', function (_event, data) {
        if (!data || data.key !== getCurrentKey()) {
          return;
        }

        writeValue(data.value);
      });

      element.on('input change', commitValue);

      scope.$on('$destroy', function () {
        element.off('input change', commitValue);

        if (unwatch) {
          unwatch();
        }

        if (unwatchSelectedKey) {
          unwatchSelectedKey();
        }

        if (unbindSync) {
          unbindSync();
        }
      });
    }
  };
}])
.directive('elxSwitchInput', [function () {
  return {
    restrict: 'A',
    link: function (scope, element, attrs) {
      function getCurrentKey() {
        return scope.selectedSetting && scope.selectedSetting.key;
      }

      function checkedFromValue(value) {
        return value === true || value === 'true' || value === 1 || value === '1';
      }

      function writeValue(value) {
        const checked = checkedFromValue(value);

        if (element[0] && element[0].checked !== checked) {
          element[0].checked = checked;
        }
      }

      function commitValue() {
        const checked = !!(element[0] && element[0].checked);
        const settingKey = getCurrentKey();

        scope.$evalAsync(function () {
          if (scope.selectedKey === settingKey) {
            scope.workingSwitchValue = checked;
            writeValue(checked);
          }

          if (scope.onSelectedSwitchChanged) {
            scope.onSelectedSwitchChanged(checked, settingKey);
          }
        });
      }

      const unwatch = scope.$watch(attrs.elxSwitchInput, function (value) {
        writeValue(value);
      });

      const unwatchSelectedKey = scope.$watch('selectedKey', function () {
        writeValue(scope.$eval(attrs.elxSwitchInput));
      });

      const unbindSync = scope.$on('elx-switch-control-sync', function (_event, data) {
        if (!data || data.key !== getCurrentKey()) {
          return;
        }

        writeValue(data.value);
      });

      element.on('change', commitValue);

      scope.$on('$destroy', function () {
        element.off('change', commitValue);

        if (unwatch) {
          unwatch();
        }

        if (unwatchSelectedKey) {
          unwatchSelectedKey();
        }

        if (unbindSync) {
          unbindSync();
        }
      });
    }
  };
}])
.directive('elxSwitchLabel', [function () {
  return {
    restrict: 'A',
    link: function (scope, element, attrs) {
      function getCurrentKey() {
        return scope.selectedSetting && scope.selectedSetting.key;
      }

      function labelFromValue(value) {
        return (
          value === true ||
          value === 'true' ||
          value === 1 ||
          value === '1'
        ) ? 'Enabled' : 'Disabled';
      }

      function writeValue(value) {
        element.text(labelFromValue(value));
      }

      const unwatch = scope.$watch(attrs.elxSwitchLabel, function (value) {
        writeValue(value);
      });

      const unwatchSelectedKey = scope.$watch('selectedKey', function () {
        writeValue(scope.$eval(attrs.elxSwitchLabel));
      });

      const unbindSync = scope.$on('elx-switch-control-sync', function (_event, data) {
        if (!data || data.key !== getCurrentKey()) {
          return;
        }

        writeValue(data.value);
      });

      scope.$on('$destroy', function () {
        if (unwatch) {
          unwatch();
        }

        if (unwatchSelectedKey) {
          unwatchSelectedKey();
        }

        if (unbindSync) {
          unbindSync();
        }
      });
    }
  };
}]);
