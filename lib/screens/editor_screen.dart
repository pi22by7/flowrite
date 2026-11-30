import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/writing_file.dart';
import '../models/lyric_document.dart';
import '../widgets/lyric_chord_layer.dart';
import '../widgets/lyric_text_field.dart';
import '../utils/markdown_headings.dart';
import '../models/sync_operation.dart';
import '../providers/settings_provider.dart';
import '../providers/sync_provider.dart';
import '../providers/theme_provider.dart';
import '../services/file_service.dart';
import '../services/rhyme_service.dart';
import '../services/syllable_service.dart';
import '../widgets/ambient_background.dart';
import '../widgets/settings_panel.dart';
import '../widgets/rhyme_dictionary_popup.dart';

class EditorScreen extends StatefulWidget {
  final WritingFile file;

  const EditorScreen({super.key, required this.file});

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final SyllableService _syllableService = SyllableService();
  final RhymeService _rhymeService = RhymeService();
  late final FileService _fileService;
  final LyricTextEditingController _controller = LyricTextEditingController();
  final TextEditingController _titleController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final FocusNode _titleFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  List<int> _syllableCounts = [];
  int _currentLine = 0;
  bool _isSaving = false;
  bool _leaving = false;
  bool _isLoadingContent = true;
  bool _loadFailed = false;
  bool _hasUnsavedChanges = false;
  bool _isAutoSaving = false;
  String _originalTitle = '';
  String _originalContent = '';
  LyricDocument _lyrics = const LyricDocument('');
  LyricChord? _editingChord;
  String _chordDraft = '';
  Timer? _autosaveTimer;
  Future<void>? _currentSaveOperation;
  // String _saveStatus = '';

  // Rhyme dictionary state
  bool _showRhymePopup = false;
  String _selectedText = '';
  Offset _popupPosition = Offset.zero;
  Timer? _selectionTimer;

  // Shimmer animation for selected word
  late AnimationController _shimmerController;
  late Animation<double> _shimmerAnimation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _fileService = FileService(
      syncProvider: Provider.of<SyncProvider>(context, listen: false),
    );

    // Initialize shimmer animation for selected word
    _shimmerController = AnimationController(
      duration: const Duration(milliseconds: 2000),
      vsync: this,
    )..repeat();
    _shimmerAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _shimmerController,
        curve: Curves.easeInOutSine,
      ),
    );

    _controller.spanBuilder = _buildColoredTextSpan;
    _loadContent().catchError((Object error) {
      debugPrint('Could not open document: $error');
      if (mounted) {
        setState(() {
          _isLoadingContent = false;
          _loadFailed = true;
        });
      }
    });
    _controller.addListener(_onTextChanged);
    _controller.addListener(_onSelectionChanged);
    _titleController.addListener(_onTitleChanged);
    _focusNode.addListener(_onBodyFocusChanged);
    _titleFocusNode.addListener(_onTitleFocusChanged);
    _initializeRhymeService();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      unawaited(_flushPendingSave());
    }
  }

  Future<void> _flushPendingSave() async {
    _autosaveTimer?.cancel();
    await _currentSaveOperation;
    if (mounted && _hasUnsavedChanges) {
      _currentSaveOperation = _autoSave();
      await _currentSaveOperation;
    }
  }

  void _onBodyFocusChanged() {
    if (!_focusNode.hasFocus && _hasUnsavedChanges) {
      _saveOnBlur();
    }
  }

  void _onTitleFocusChanged() {
    if (!_titleFocusNode.hasFocus && _hasUnsavedChanges) {
      _saveOnBlur();
    }
  }

  void _saveOnBlur() {
    // Cancel any pending autosave timer since we're saving now
    _autosaveTimer?.cancel();
    if (_hasUnsavedChanges && _currentSaveOperation == null) {
      _currentSaveOperation = _autoSave();
    }
  }

  Future<void> _initializeRhymeService() async {
    try {
      await _rhymeService.initialize();
      if (mounted) {
        setState(() {}); // Refresh UI to show CMU status
      }
    } catch (e) {
      debugPrint('Failed to initialize rhyme service: $e');
    }
  }

  Future<void> _loadContent() async {
    _rhymeService.reset();
    final content = await widget.file.readContent();

    // Split content into title and body if it contains a separator
    String title = widget.file.name;
    String body = content;

    if (content.startsWith('# ')) {
      // Look for the first line starting with '# ' as title
      final lines = content.split('\n');
      if (lines.isNotEmpty && lines[0].startsWith('# ')) {
        title = lines[0].substring(2).trim(); // Remove '# ' prefix
        body = lines.length > 1 ? lines.sublist(1).join('\n') : '';
      }
    }

    if (!mounted) return;
    _lyrics = LyricDocument.decode(body);
    _titleController.text = title;
    _controller.text = _lyrics.text;
    _originalTitle = title;
    _originalContent = _lyrics.encode();
    _isLoadingContent = false;
    _hasUnsavedChanges = false;
    _updateSyllableCounts();
  }

  void _onTextChanged() {
    if (_isLoadingContent) return;
    if (_lyrics.text != _controller.text) _editingChord = null;
    _lyrics = _controller.updateDocument(_lyrics);
    _rhymeService.reset();
    _updateSyllableCounts();
    _updateCurrentLine();
    _checkForChanges();
    _startAutosaveTimer();
  }

  void _onTitleChanged() {
    if (_isLoadingContent) return;
    _checkForChanges();
    _startAutosaveTimer();
  }

  void _checkForChanges() {
    setState(() {
      _hasUnsavedChanges = _titleController.text != _originalTitle ||
          _lyrics.encode() != _originalContent;
    });
  }

  void _startAutosaveTimer() {
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(const Duration(seconds: 3), () {
      if (_hasUnsavedChanges && _currentSaveOperation == null) {
        _currentSaveOperation = _autoSave();
      }
    });
  }

  Future<void> _autoSave() async {
    return _performSave(showFeedback: false);
  }

  void _updateSyllableCounts() {
    setState(() {
      _syllableCounts = _controller.text
          .split('\n')
          .map((line) => isMarkdownHeading(line)
              ? 0
              : _syllableService.countSyllablesInText(line))
          .toList();
    });
  }

  void _updateCurrentLine() {
    final text = _controller.text;
    final selection = _controller.selection;
    if (!selection.isValid) return;

    final beforeCursor = text.substring(0, selection.start);
    final newLineCount = '\n'.allMatches(beforeCursor).length;

    setState(() {
      _currentLine = newLineCount;
    });
  }

  void _onSelectionChanged() {
    _updateCurrentLine();

    // Cancel any existing timer
    _selectionTimer?.cancel();

    // If popup is open and we have a valid selection, update it
    if (_showRhymePopup) {
      final selection = _controller.selection;
      if (selection.isValid && !selection.isCollapsed) {
        final selectedText =
            _controller.text.substring(selection.start, selection.end).trim();
        if (selectedText.isNotEmpty &&
            RegExp(r'[a-zA-Z]').hasMatch(selectedText)) {
          debugPrint(
              '🔄 Selection changed while popup open: "$_selectedText" -> "$selectedText"');
          if (_selectedText != selectedText) {
            // Update popup with new selection
            _showRhymeDictionary(selectedText, selection);
          }
          return; // Don't hide the popup, just update it
        }
      }
      // Hide popup if selection is invalid
      debugPrint('❌ Invalid selection, closing popup');
      setState(() {
        _showRhymePopup = false;
      });
    }

    // Trigger rebuild to update rhyme button highlighting
    if (mounted) {
      setState(() {});
    }
  }

  void _showRhymeDictionary(String text, TextSelection selection) {
    final screenSize = MediaQuery.of(context).size;
    final isTablet = screenSize.width > 600;

    // Responsive popup dimensions
    final popupWidth = (screenSize.width * 0.9).clamp(280.0, 400.0);
    final maxPopupHeight = screenSize.height * 0.6;

    double popupX, popupY;

    if (isTablet) {
      // Tablet: Show to the side if possible, otherwise center
      popupX = screenSize.width * 0.6;
      popupY = screenSize.height * 0.2;

      // Adjust if would go off screen
      if (popupX + popupWidth > screenSize.width - 20) {
        popupX = (screenSize.width - popupWidth) / 2;
      }
    } else {
      // Mobile: Center horizontally, position in bottom half
      popupX = (screenSize.width - popupWidth) / 2;
      popupY = screenSize.height * 0.4;
    }

    // Ensure popup stays within bounds
    popupX = popupX.clamp(10.0, screenSize.width - popupWidth - 10);
    popupY = popupY.clamp(100.0, screenSize.height - 100.0);

    // Adjust if would exceed max height
    if (popupY + maxPopupHeight > screenSize.height - 60) {
      popupY = screenSize.height - maxPopupHeight - 60;
    }

    setState(() {
      _selectedText = text;
      _popupPosition = Offset(popupX, popupY);
      _showRhymePopup = true;
    });
  }

  void _onRhymeWordTap(String rhymeWord) {
    final selection = _controller.selection;
    if (!selection.isValid) return;

    // Replace selected text with the rhyme word
    final newText = _controller.text.replaceRange(
      selection.start,
      selection.end,
      rhymeWord,
    );

    _controller.value = _controller.value.copyWith(
      text: newText,
      selection: TextSelection.collapsed(
        offset: selection.start + rhymeWord.length,
      ),
    );

    setState(() {
      _showRhymePopup = false;
    });
  }

  void _closeRhymePopup() {
    setState(() {
      _showRhymePopup = false;
    });
  }

  void _showRhymePopupManually() {
    final selection = _controller.selection;
    if (!selection.isValid || selection.isCollapsed) return;

    final selectedText =
        _controller.text.substring(selection.start, selection.end).trim();
    if (selectedText.isEmpty || !RegExp(r'[a-zA-Z]').hasMatch(selectedText)) {
      return;
    }

    _showRhymeDictionary(selectedText, selection);
  }

  List<Map<String, dynamic>> _getLineOffsets(TextPainter textPainter) {
    List<Map<String, dynamic>> offsets = [];
    final lineMetrics = textPainter.computeLineMetrics();
    final text = _controller.text;
    final logicalLines = text.split('\n');

    // Map visual lines to logical lines
    int visualLineIndex = 0;
    for (int logicalLineIndex = 0;
        logicalLineIndex < logicalLines.length;
        logicalLineIndex++) {
      if (visualLineIndex >= lineMetrics.length) break;

      // Calculate starting offset for this logical line
      double startOffset = 0.0;
      for (int i = 0; i < visualLineIndex; i++) {
        startOffset += lineMetrics[i].height;
      }

      // Count total height of all visual lines for this logical line
      double totalHeight = 0.0;

      // A logical line ends when we hit a hardBreak or reach the end
      while (visualLineIndex < lineMetrics.length) {
        final metric = lineMetrics[visualLineIndex];
        totalHeight += metric.height;
        visualLineIndex++;

        // Check if this visual line ends the logical line (has hard break)
        if (metric.hardBreak || visualLineIndex >= lineMetrics.length) {
          break;
        }
      }

      // Store the offset and total height for this logical line
      offsets.add({
        'offset': startOffset,
        'height': totalHeight,
      });
    }

    return offsets;
  }

  TextSpan _buildColoredTextSpan(String text, TextStyle baseStyle) =>
      buildLyricMarkdownSpan(text, baseStyle,
          lyricLineBuilder: _colorWordsInLine);

  List<TextSpan> _colorWordsInLine(String line, TextStyle baseStyle) {
    final List<TextSpan> spans = [];
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    final colorScheme = Theme.of(context).colorScheme;

    // If rhyme coloring is disabled or focus mode is on, return the whole line as one span
    if (!settings.showRhymes || settings.focusMode) {
      return [TextSpan(text: line, style: baseStyle)];
    }

    // Updated regex pattern to handle special characters better
    final pattern = RegExp(r'([^\s]+|\s+)');
    final matches = pattern.allMatches(line);

    for (final match in matches) {
      final word = match.group(0)!;
      if (RegExp(r'\s+').hasMatch(word)) {
        spans.add(TextSpan(text: word, style: baseStyle));
      } else {
        // Extract only letters for rhyme checking
        final letters = word.toLowerCase().replaceAll(RegExp(r'[^a-zA-Z]'), '');
        final color = letters.isEmpty
            ? baseStyle.color!
            : _rhymeService.getRhymeColor(letters);

        // Check if this word matches the selected text for shimmer effect
        final isSelectedWord = _showRhymePopup &&
            _selectedText.isNotEmpty &&
            letters ==
                _selectedText
                    .toLowerCase()
                    .replaceAll(RegExp(r'[^a-zA-Z]'), '');

        // Apply shimmer effect to selected word
        if (isSelectedWord) {
          final shimmerValue = _shimmerAnimation.value;
          // Create a gentle shimmer that oscillates the alpha
          final shimmerAlpha = 0.15 +
              (0.15 *
                  ((shimmerValue < 0.5
                      ? shimmerValue * 2
                      : (1 - shimmerValue) * 2)));
          spans.add(TextSpan(
            text: word,
            style: baseStyle.copyWith(
              color: color,
              backgroundColor:
                  colorScheme.primary.withValues(alpha: shimmerAlpha),
            ),
          ));
        } else {
          spans.add(TextSpan(
            text: word,
            style: baseStyle.copyWith(color: color),
          ));
        }
      }
    }

    return spans;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoadingContent) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_loadFailed) {
      return Scaffold(
          appBar: AppBar(title: const Text('Unable to open song')),
          body: const Center(
              child: Text(
                  'Try reopening this song. Your saved data has not been changed.')));
    }
    return PopScope(
      canPop: !_hasUnsavedChanges && _currentSaveOperation == null,
      onPopInvokedWithResult: (bool didPop, Object? result) async {
        if (didPop || _leaving) return;
        _leaving = true;
        try {
          await _flushPendingSave();
          if (!context.mounted) return;
          if (!_hasUnsavedChanges) {
            Navigator.pop(context);
          } else {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text(
                    'Could not save locally. Please save before leaving.')));
          }
        } finally {
          _leaving = false;
        }
      },
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final theme = Theme.of(context);
          final colorScheme = theme.colorScheme;
          final settings = Provider.of<SettingsProvider>(context);

          final textStyle = lyricLayoutStyle(TextStyle(
            fontFamily: settings.fontFamily,
            fontSize: settings.fontSize,
            height: settings.lineHeight,
            color: colorScheme.onSurface,
            letterSpacing: 0.2,
          ));

          return Scaffold(
            backgroundColor: Colors.transparent,
            body: AmbientBackground(
              baseColor: colorScheme.surface,
              showTexture: false, // Disabled texture for cleaner look
              textureType: TextureType.paper,
              showGradient: false, // Disabled gradient for cleaner look
              child: Stack(
                children: [
                  // Very subtle vignette for gentle focus
                  Positioned.fill(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: Alignment.center,
                          radius: 1.5,
                          colors: [
                            Colors.transparent,
                            Colors.transparent,
                            colorScheme.surface.withValues(alpha: 0.1),
                          ],
                          stops: const [0.0, 0.8, 1.0],
                        ),
                      ),
                    ),
                  ),

                  // Main content
                  SafeArea(
                    child: Stack(
                      children: [
                        Column(
                          children: [
                            _buildMinimalAppBar(colorScheme, settings),
                            Expanded(
                              child: _buildEditor(
                                constraints,
                                textStyle,
                                colorScheme,
                                settings,
                              ),
                            ),
                          ],
                        ),

                        // Rhyme dictionary popup overlay
                        if (_showRhymePopup)
                          RhymeDictionaryPopup(
                            key: ValueKey(
                                _selectedText), // Force rebuild when text changes
                            selectedText: _selectedText,
                            position: _popupPosition,
                            onClose: _closeRhymePopup,
                            onWordTap: _onRhymeWordTap,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMinimalAppBar(
      ColorScheme colorScheme, SettingsProvider settings) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: BoxDecoration(
        // Ghost-like: nearly transparent
        color: colorScheme.surface.withValues(alpha: 0.7),
        // Remove bottom border for cleaner look
      ),
      child: Row(
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _handleBackPress(),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  // Ghost-style: nearly invisible
                  border: Border.all(
                    color: colorScheme.outline.withValues(alpha: 0.06),
                  ),
                  color: colorScheme.surfaceContainerLowest
                      .withValues(alpha: 0.3),
                ),
                child: Icon(
                  Icons.arrow_back_rounded,
                  size: 20,
                  // Ghost-style: more subtle
                  color: colorScheme.onSurface.withValues(alpha: 0.4),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Edit Song',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                ),
                const SizedBox(height: 2),
                Consumer<SyncProvider>(
                  builder: (context, syncProvider, child) {
                    String statusText =
                        '${_syllableCounts.length} ${_syllableCounts.length == 1 ? 'line' : 'lines'}';

                    // Add sync status if signed in
                    if (syncProvider.isCloudConfigured) {
                      switch (syncProvider.syncStatus) {
                        case SyncStatus.syncing:
                          statusText += ' • Syncing...';
                          break;
                        case SyncStatus.pending:
                          statusText += ' • Pending sync';
                          break;
                        case SyncStatus.error:
                          statusText += ' • Sync error';
                          break;
                        case SyncStatus.synced:
                          statusText += ' • Synced';
                          break;
                        default:
                          break;
                      }
                    }

                    return Text(
                      statusText,
                      style:
                          Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurface
                                    .withValues(alpha: 0.5),
                              ),
                    );
                  },
                ),
              ],
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: 'Attach chord to lyric',
                child: _buildHeaderButton(
                  icon: Icons.music_note_rounded,
                  onPressed: _controller.selection.isValid
                      ? () => _editChord()
                      : null,
                  colorScheme: colorScheme,
                  isHighlighted: _editingChord != null,
                ),
              ),
              const SizedBox(width: 8),
              _buildSectionMenuButton(colorScheme, settings),
              const SizedBox(width: 8),
              _buildHeaderButton(
                icon: Icons.menu_book_rounded,
                onPressed: _showRhymePopupManually,
                colorScheme: colorScheme,
                isHighlighted: _controller.selection.isValid &&
                    !_controller.selection.isCollapsed,
              ),
              const SizedBox(width: 8),
              _buildHeaderButton(
                icon: Icons.settings_rounded,
                onPressed: () => _showSettings(context),
                colorScheme: colorScheme,
              ),
              const SizedBox(width: 8),
              _buildHeaderButton(
                icon: (_isSaving || _isAutoSaving)
                    ? Icons.sync_rounded
                    : _hasUnsavedChanges
                        ? Icons.circle_outlined
                        : Icons.check_rounded,
                onPressed:
                    (_isSaving || _isAutoSaving) ? null : _saveContent,
                colorScheme: colorScheme,
                isLoading: _isSaving || _isAutoSaving,
                showBadge: _hasUnsavedChanges && !_isAutoSaving,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSectionMenuButton(
      ColorScheme colorScheme, SettingsProvider settings) {
    return PopupMenuButton<String>(
      tooltip: 'Song sections & chords',
      onSelected: (value) {
        if (value == '_toggle_chords') {
          _setChordVisibility(!settings.showChords);
        } else {
          _insertHeading(value);
        }
      },
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      itemBuilder: (context) => [
        for (final section in [
          'Verse',
          'Chorus',
          'Pre-Chorus',
          'Bridge',
          'Intro',
          'Outro'
        ])
          PopupMenuItem(value: section, child: Text('Insert $section')),
        const PopupMenuDivider(),
        const PopupMenuItem(
            value: '_format', child: Text('Turn current line into heading')),
        const PopupMenuItem(
            value: '_remove', child: Text('Remove heading formatting')),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: '_toggle_chords',
          child: Row(
            children: [
              Icon(
                settings.showChords
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 18,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Text(settings.showChords ? 'Hide chords' : 'Show chords'),
            ],
          ),
        ),
      ],
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: colorScheme.primary.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: colorScheme.primary.withValues(alpha: 0.2),
            width: 1,
          ),
        ),
        child: Icon(
          Icons.segment_rounded,
          size: 20,
          color: colorScheme.primary,
        ),
      ),
    );
  }

  Widget _buildHeaderButton({
    required IconData icon,
    required VoidCallback? onPressed,
    required ColorScheme colorScheme,
    bool isLoading = false,
    bool showBadge = false,
    bool isHighlighted = false,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: isHighlighted
                    ? colorScheme.primary.withValues(alpha: 0.2)
                    : onPressed != null
                        ? colorScheme.primary.withValues(alpha: 0.1)
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isHighlighted
                      ? colorScheme.primary
                      : onPressed != null
                          ? colorScheme.primary.withValues(alpha: 0.2)
                          : colorScheme.outline.withValues(alpha: 0.1),
                  width: isHighlighted ? 2 : 1,
                ),
              ),
              child: isLoading
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.primary,
                      ),
                    )
                  : Icon(
                      icon,
                      size: 20,
                      color: onPressed != null
                          ? colorScheme.primary
                          : colorScheme.onSurface.withValues(alpha: 0.3),
                    ),
            ),
            if (showBadge)
              Positioned(
                right: 4,
                top: 4,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: colorScheme.error,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEditor(
    BoxConstraints constraints,
    TextStyle textStyle,
    ColorScheme colorScheme,
    SettingsProvider settings,
  ) {
    final titleStyle = Theme.of(context).textTheme.headlineSmall?.copyWith(
              fontFamily: 'Spectral',
              fontWeight: FontWeight.w500,
              color: colorScheme.onSurface,
            ) ??
        textStyle.copyWith(fontSize: 24, fontWeight: FontWeight.w500);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      child: Align(
        alignment: Alignment.topCenter,
        // Center the content horizontally
        child: Container(
          // Max width for centered composition (journal-like)
          constraints: BoxConstraints(
            maxWidth: constraints.maxWidth > 800 ? 700 : constraints.maxWidth,
          ),
          child: SingleChildScrollView(
            controller: _scrollController,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Song title
                TextField(
                  controller: _titleController,
                  focusNode: _titleFocusNode,
                  style: titleStyle,
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: 'Song Title',
                    hintStyle: titleStyle.copyWith(
                      color: colorScheme.onSurface.withValues(alpha: 0.4),
                    ),
                    contentPadding: EdgeInsets.zero,
                    isDense: true,
                  ),
                  maxLines: 1,
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) => _focusNode.requestFocus(),
                ),

                // Ornamental divider - poetic and elegant
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 24),
                  child: Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 1,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                Colors.transparent,
                                colorScheme.outline.withValues(alpha: 0.2),
                                colorScheme.primary.withValues(alpha: 0.3),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Icon(
                          Icons.fiber_manual_record,
                          size: 4,
                          color: colorScheme.primary.withValues(alpha: 0.5),
                        ),
                      ),
                      Expanded(
                        child: Container(
                          height: 1,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                colorScheme.primary.withValues(alpha: 0.3),
                                colorScheme.outline.withValues(alpha: 0.2),
                                Colors.transparent,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Body content editor
                LayoutBuilder(builder: (context, bodyConstraints) {
                  final lyricWidth = max(0.0, bodyConstraints.maxWidth - 50);
                  final scaler = MediaQuery.textScalerOf(context);
                  final hasChords = settings.showChords &&
                      (_lyrics.chords.isNotEmpty || _editingChord != null);
                  final painter = TextPainter(
                    text: _buildColoredTextSpan(
                        _controller.text,
                        lyricLayoutStyle(textStyle,
                            hasChords: hasChords, textScaler: scaler)),
                    textDirection: TextDirection.ltr,
                    textScaler: MediaQuery.textScalerOf(context),
                    strutStyle: lyricStrutStyle(textStyle,
                        hasChords: hasChords, textScaler: scaler),
                  )..layout(maxWidth: lyricParagraphWidth(lyricWidth));
                  final lineOffsets = _getLineOffsets(painter);
                  final metrics = painter.computeLineMetrics();
                  final inset = hasChords && metrics.isNotEmpty
                      ? lyricChordTopInset(
                          metrics.first.baseline, textStyle, scaler)
                      : 0.0;
                  for (final line in lineOffsets) {
                    line['offset'] = (line['offset'] as double) + inset;
                  }
                  painter.dispose();
                  return Stack(
                    children: [
                      SizedBox(
                        width: lyricWidth,
                        child: LyricChordLayer(
                          visible: settings.showChords,
                          document: _lyrics,
                          style: textStyle,
                          onEdit: (chord) => _editChord(chord),
                          onMove: _moveChord,
                          editingChord: _editingChord,
                          onCommit: _commitChord,
                          onDraftChanged: (label) => _chordDraft = label,
                          onCancel: () => setState(() => _editingChord = null),
                          child: LyricTextField(
                            hasChords: hasChords,
                            controller: _controller,
                            focusNode: _focusNode,
                            style: textStyle,
                            animation:
                                _showRhymePopup ? _shimmerAnimation : null,
                            contextMenuBuilder: (context, editableTextState) =>
                                AdaptiveTextSelectionToolbar.buttonItems(
                              anchors: editableTextState.contextMenuAnchors,
                              buttonItems: [
                                ...editableTextState.contextMenuButtonItems,
                                ContextMenuButtonItem(
                                  label: 'Section heading',
                                  onPressed: () {
                                    editableTextState.hideToolbar();
                                    _insertHeading('_format');
                                  },
                                ),
                                ContextMenuButtonItem(
                                  label: 'Attach chord',
                                  onPressed: () {
                                    editableTextState.hideToolbar();
                                    _editChord();
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (settings.showSyllables && !settings.focusMode)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: _SyllableCountPainter(
                                lineOffsets: lineOffsets,
                                syllableCounts: _syllableCounts,
                                currentLine: _currentLine,
                                textStyle: TextStyle(
                                  color: colorScheme.primary
                                      .withValues(alpha: 0.7),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                                highlightColor: !hasChords
                                    ? colorScheme.primary
                                        .withValues(alpha: 0.05)
                                    : Colors.transparent,
                                activeTextColor: colorScheme.primary,
                                inactiveTextColor: colorScheme.onSurface
                                    .withValues(alpha: 0.3),
                                useDotPattern: settings.syllableDotPattern,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _setChordVisibility(bool visible) {
    final chord = _editingChord;
    if (!visible && chord != null) {
      _commitChord(chord, _chordDraft.trim());
    }
    context.read<SettingsProvider>().setShowChords(visible);
  }

  void _insertHeading(String option) {
    _controller.value = option == '_format' || option == '_remove'
        ? formatSectionHeading(_controller.value, remove: option == '_remove')
        : insertSectionHeading(_controller.value, option);
    _focusNode.requestFocus();
  }

  void _chordsChanged(List<LyricChord> chords) {
    setState(() => _lyrics = LyricDocument(_controller.text, chords));
    _checkForChanges();
    _startAutosaveTimer();
  }

  void _moveChord(LyricChord chord, int offset) {
    _chordsChanged([
      for (final existing in _lyrics.chords)
        if (existing != chord && existing.start != offset) existing,
      LyricChord(
          offset, LyricDocument.wordEnd(_controller.text, offset), chord.label),
    ]);
  }

  void _editChord([LyricChord? chord]) {
    final selection = _controller.selection;
    if (chord == null && !selection.isValid) return;
    var start = chord?.start ?? selection.start;
    if (chord == null && !selection.isCollapsed) {
      while (start < selection.end &&
          RegExp(r'\s').hasMatch(_controller.text[start])) {
        start++;
      }
    }
    final snapshot = _controller.text;
    if (start >= snapshot.length || RegExp(r'\s').hasMatch(snapshot[start])) {
      return;
    }
    chord ??= _lyrics.chords.where((c) => c.start == start).firstOrNull;
    context.read<SettingsProvider>().setShowChords(true);
    setState(() {
      _editingChord = chord ??
          LyricChord(start, LyricDocument.wordEnd(snapshot, start), '');
      _chordDraft = _editingChord!.label;
    });
  }

  void _commitChord(LyricChord chord, String label) {
    if (_editingChord != chord) return;
    setState(() => _editingChord = null);
    _chordsChanged([
      for (final existing in _lyrics.chords)
        if (existing.start != chord.start) existing,
      if (label.isNotEmpty) LyricChord(chord.start, chord.end, label),
    ]);
  }

  void _showSettings(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Consumer<ThemeProvider>(
        builder: (context, themeProvider, __) {
          final theme = themeProvider.currentTheme;
          return Theme(
            data: theme,
            child: DraggableScrollableSheet(
              initialChildSize: 0.7,
              minChildSize: 0.5,
              maxChildSize: 0.95,
              expand: false,
              builder: (context, scrollController) => DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(20),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(20),
                  ),
                  child: SingleChildScrollView(
                    controller: scrollController,
                    child: const SettingsPanel(),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _handleBackPress() {
    Navigator.maybePop(context);
  }

  Future<void> _saveContent() async {
    // Wait for any ongoing save operation to complete first
    if (_currentSaveOperation != null) {
      await _currentSaveOperation;
      if (!_hasUnsavedChanges || !mounted) return;
    }

    _currentSaveOperation = _performSave(showFeedback: true);
    await _currentSaveOperation;
  }

  Future<void> _performSave({bool showFeedback = false}) async {
    setState(() {
      _isSaving =
          showFeedback; // Only show manual save indicator for manual saves
      if (!showFeedback) _isAutoSaving = true;
    });

    try {
      final title = _titleController.text.trim();
      final body = _lyrics.encode();

      // Combine title and body content with markdown-style header
      String combinedContent = body;
      if (title.isNotEmpty) {
        combinedContent = '# $title\n$body';
      }

      // Save the content first
      final (success, message) = await _fileService.saveFile(
        widget.file,
        combinedContent,
      );

      // Then rename the file if title changed and save was successful
      if (success && title != widget.file.name && title.isNotEmpty) {
        await _fileService.renameFile(widget.file, title);
      }

      if (success && mounted) {
        // If the user kept typing while this save was in flight, the file
        // on disk only has the `title`/`body` snapshot captured above -
        // don't mark those newer edits as saved, or they'd never get
        // written (the next autosave won't fire because _hasUnsavedChanges
        // would already read false).
        final editedDuringSave =
            _titleController.text.trim() != title || _lyrics.encode() != body;

        if (editedDuringSave) {
          _startAutosaveTimer();
        } else {
          setState(() {
            _originalTitle = _titleController.text;
            _originalContent = body;
            _hasUnsavedChanges = false;
          });
        }
      }

      if (showFeedback && mounted) {
        final colorScheme = Theme.of(context).colorScheme;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                if (success) ...[
                  Icon(
                    Icons.check_circle_rounded,
                    color: colorScheme.onPrimary,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    success ? 'Words saved ✨' : message,
                    style: TextStyle(
                      color: colorScheme.onPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            duration: const Duration(seconds: 2),
            backgroundColor: success ? colorScheme.primary : colorScheme.error,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        );
      }
    } catch (e) {
      debugPrint('Save failed: $e');
      if (showFeedback && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error saving file: $e'),
            duration: const Duration(seconds: 2),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _isAutoSaving = false;
        });
      }
      _currentSaveOperation = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autosaveTimer?.cancel();
    _selectionTimer?.cancel();
    _shimmerController.dispose();
    _controller.dispose();
    _titleController.dispose();
    _focusNode.dispose();
    _titleFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }
}

class _SyllableCountPainter extends CustomPainter {
  final List<Map<String, dynamic>> lineOffsets;
  final List<int> syllableCounts;
  final int currentLine;
  final TextStyle textStyle;
  final Color highlightColor;
  final Color activeTextColor;
  final Color inactiveTextColor;
  final bool useDotPattern;

  _SyllableCountPainter({
    required this.lineOffsets,
    required this.syllableCounts,
    required this.currentLine,
    required this.textStyle,
    required this.highlightColor,
    required this.activeTextColor,
    required this.inactiveTextColor,
    this.useDotPattern = true,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (int i = 0; i < lineOffsets.length && i < syllableCounts.length; i++) {
      final lineInfo = lineOffsets[i];
      final offsetY = lineInfo['offset'] as double;
      final height = lineInfo['height'] as double;

      // Draw subtle glow for current line (not a solid block)
      if (i == currentLine && highlightColor.a > 0) {
        // Create a soft glow effect with gradient
        final glowRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(-10, offsetY - 2, size.width + 20, height + 4),
          const Radius.circular(12),
        );

        final glowPaint = Paint()
          ..shader = RadialGradient(
            center: Alignment.centerLeft,
            radius: 1.5,
            colors: [
              highlightColor.withValues(alpha: 0.15),
              highlightColor.withValues(alpha: 0.05),
              Colors.transparent,
            ],
            stops: const [0.0, 0.5, 1.0],
          ).createShader(glowRect.outerRect);

        canvas.drawRRect(glowRect, glowPaint);
      }

      // Draw visual dots for syllable count
      final syllableCount = syllableCounts[i];
      if (syllableCount == 0) continue;
      final isActive = i == currentLine;
      final dotColor = isActive ? activeTextColor : inactiveTextColor;

      // Use dots for counts up to 12, otherwise show number
      if (useDotPattern && syllableCount <= 12) {
        final dotSize = 4.0;

        // Fixed position on the right side (further right to avoid text clash)
        final centerX = size.width - 16;
        // Add slight offset to optically center the shapes with the text baseline
        final centerY = offsetY + (height / 2) + 3;

        final dotPaint = Paint()
          ..color = dotColor
          ..style = PaintingStyle.fill;

        // Draw shape made of dots based on syllable count
        _drawSyllableShape(canvas, syllableCount, centerX, centerY, dotSize,
            dotPaint, isActive);
      } else {
        // For longer lines, show number instead
        final textSpan = TextSpan(
          text: '$syllableCount',
          style: textStyle.copyWith(
            color: dotColor,
            fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
            fontSize: 11,
          ),
        );

        final textPainter = TextPainter(
          text: textSpan,
          textDirection: TextDirection.ltr,
        );

        textPainter.layout(minWidth: 0, maxWidth: 50);

        final position = Offset(
          size.width - textPainter.width - 16,
          offsetY + (height - textPainter.height) / 2,
        );

        textPainter.paint(canvas, position);
      }
    }
  }

  /// Draw shapes made of dots based on syllable count
  /// All shapes stay in fixed position and are made of small dots
  void _drawSyllableShape(Canvas canvas, int syllableCount, double x, double y,
      double dotSize, Paint paint, bool isActive) {
    final radius = dotSize / 2;
    final spacing = 3.5; // Spacing between dots

    switch (syllableCount) {
      case 1:
        // Single dot •
        canvas.drawCircle(Offset(x, y), radius, paint);
        break;

      case 2:
        // Two dots vertically ⁚
        canvas.drawCircle(Offset(x, y - spacing), radius, paint);
        canvas.drawCircle(Offset(x, y + spacing), radius, paint);
        break;

      case 3:
        // Triangle made of 3 dots ∴
        canvas.drawCircle(Offset(x, y - spacing), radius, paint);
        canvas.drawCircle(Offset(x - spacing, y + spacing), radius, paint);
        canvas.drawCircle(Offset(x + spacing, y + spacing), radius, paint);
        break;

      case 4:
        // Square made of 4 dots ∷
        canvas.drawCircle(Offset(x - spacing, y - spacing), radius, paint);
        canvas.drawCircle(Offset(x + spacing, y - spacing), radius, paint);
        canvas.drawCircle(Offset(x - spacing, y + spacing), radius, paint);
        canvas.drawCircle(Offset(x + spacing, y + spacing), radius, paint);
        break;

      case 5:
        // Pentagon - 5 dots in circle
        _drawDotsInCircle(canvas, x, y, radius, spacing * 1.8, 5, paint);
        break;

      case 6:
        // Hexagon - 6 dots in circle
        _drawDotsInCircle(canvas, x, y, radius, spacing * 1.8, 6, paint);
        break;

      case 7:
        // 7 dots - hexagon + center
        _drawDotsInCircle(canvas, x, y, radius, spacing * 1.8, 6, paint);
        canvas.drawCircle(Offset(x, y), radius, paint);
        break;

      case 8:
        // 8 dots - two squares stacked
        final s = spacing * 0.8;
        canvas.drawCircle(Offset(x - s, y - spacing * 1.5), radius, paint);
        canvas.drawCircle(Offset(x + s, y - spacing * 1.5), radius, paint);
        canvas.drawCircle(Offset(x - s, y - spacing * 0.5), radius, paint);
        canvas.drawCircle(Offset(x + s, y - spacing * 0.5), radius, paint);
        canvas.drawCircle(Offset(x - s, y + spacing * 0.5), radius, paint);
        canvas.drawCircle(Offset(x + s, y + spacing * 0.5), radius, paint);
        canvas.drawCircle(Offset(x - s, y + spacing * 1.5), radius, paint);
        canvas.drawCircle(Offset(x + s, y + spacing * 1.5), radius, paint);
        break;

      case 9:
        // 9 dots - 3x3 grid
        for (int row = -1; row <= 1; row++) {
          for (int col = -1; col <= 1; col++) {
            canvas.drawCircle(
              Offset(x + col * spacing, y + row * spacing),
              radius,
              paint,
            );
          }
        }
        break;

      case 10:
        // 10 dots - two pentagons
        _drawDotsInCircle(
            canvas, x, y - spacing, radius, spacing * 1.5, 5, paint);
        _drawDotsInCircle(
            canvas, x, y + spacing, radius, spacing * 1.5, 5, paint);
        break;

      case 11:
        // 11 dots - hexagon + pentagon
        _drawDotsInCircle(
            canvas, x, y - spacing, radius, spacing * 1.4, 6, paint);
        _drawDotsInCircle(
            canvas, x, y + spacing, radius, spacing * 1.4, 5, paint);
        break;

      case 12:
        // 12 dots - two hexagons
        _drawDotsInCircle(
            canvas, x, y - spacing, radius, spacing * 1.4, 6, paint);
        _drawDotsInCircle(
            canvas, x, y + spacing, radius, spacing * 1.4, 6, paint);
        break;

      default:
        // Fallback to single dot
        canvas.drawCircle(Offset(x, y), radius, paint);
    }
  }

  /// Helper to draw dots arranged in a circle (for pentagon, hexagon, etc.)
  void _drawDotsInCircle(Canvas canvas, double centerX, double centerY,
      double dotRadius, double circleRadius, int count, Paint paint) {
    final angleStep = (2 * pi) / count;
    for (int i = 0; i < count; i++) {
      final angle = angleStep * i - pi / 2; // Start from top
      final x = centerX + circleRadius * cos(angle);
      final y = centerY + circleRadius * sin(angle);
      canvas.drawCircle(Offset(x, y), dotRadius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SyllableCountPainter oldDelegate) {
    return oldDelegate.lineOffsets != lineOffsets ||
        oldDelegate.syllableCounts != syllableCounts ||
        oldDelegate.currentLine != currentLine ||
        oldDelegate.useDotPattern != useDotPattern;
  }
}
