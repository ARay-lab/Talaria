// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
class $CachedMessagesTable extends CachedMessages
    with TableInfo<$CachedMessagesTable, CachedMessage> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CachedMessagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _segmentIdMeta = const VerificationMeta(
    'segmentId',
  );
  @override
  late final GeneratedColumn<int> segmentId = GeneratedColumn<int>(
    'segment_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _roleMeta = const VerificationMeta('role');
  @override
  late final GeneratedColumn<String> role = GeneratedColumn<String>(
    'role',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _contentMdMeta = const VerificationMeta(
    'contentMd',
  );
  @override
  late final GeneratedColumn<String> contentMd = GeneratedColumn<String>(
    'content_md',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _openuiDslMeta = const VerificationMeta(
    'openuiDsl',
  );
  @override
  late final GeneratedColumn<String> openuiDsl = GeneratedColumn<String>(
    'openui_dsl',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _toolTraceJsonMeta = const VerificationMeta(
    'toolTraceJson',
  );
  @override
  late final GeneratedColumn<String> toolTraceJson = GeneratedColumn<String>(
    'tool_trace_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _quoteRefJsonMeta = const VerificationMeta(
    'quoteRefJson',
  );
  @override
  late final GeneratedColumn<String> quoteRefJson = GeneratedColumn<String>(
    'quote_ref_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _attachmentsJsonMeta = const VerificationMeta(
    'attachmentsJson',
  );
  @override
  late final GeneratedColumn<String> attachmentsJson = GeneratedColumn<String>(
    'attachments_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _sourceTypeMeta = const VerificationMeta(
    'sourceType',
  );
  @override
  late final GeneratedColumn<String> sourceType = GeneratedColumn<String>(
    'source_type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('user'),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    segmentId,
    role,
    contentMd,
    openuiDsl,
    toolTraceJson,
    quoteRefJson,
    attachmentsJson,
    sourceType,
    createdAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cached_messages';
  @override
  VerificationContext validateIntegrity(
    Insertable<CachedMessage> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('segment_id')) {
      context.handle(
        _segmentIdMeta,
        segmentId.isAcceptableOrUnknown(data['segment_id']!, _segmentIdMeta),
      );
    } else if (isInserting) {
      context.missing(_segmentIdMeta);
    }
    if (data.containsKey('role')) {
      context.handle(
        _roleMeta,
        role.isAcceptableOrUnknown(data['role']!, _roleMeta),
      );
    } else if (isInserting) {
      context.missing(_roleMeta);
    }
    if (data.containsKey('content_md')) {
      context.handle(
        _contentMdMeta,
        contentMd.isAcceptableOrUnknown(data['content_md']!, _contentMdMeta),
      );
    } else if (isInserting) {
      context.missing(_contentMdMeta);
    }
    if (data.containsKey('openui_dsl')) {
      context.handle(
        _openuiDslMeta,
        openuiDsl.isAcceptableOrUnknown(data['openui_dsl']!, _openuiDslMeta),
      );
    }
    if (data.containsKey('tool_trace_json')) {
      context.handle(
        _toolTraceJsonMeta,
        toolTraceJson.isAcceptableOrUnknown(
          data['tool_trace_json']!,
          _toolTraceJsonMeta,
        ),
      );
    }
    if (data.containsKey('quote_ref_json')) {
      context.handle(
        _quoteRefJsonMeta,
        quoteRefJson.isAcceptableOrUnknown(
          data['quote_ref_json']!,
          _quoteRefJsonMeta,
        ),
      );
    }
    if (data.containsKey('attachments_json')) {
      context.handle(
        _attachmentsJsonMeta,
        attachmentsJson.isAcceptableOrUnknown(
          data['attachments_json']!,
          _attachmentsJsonMeta,
        ),
      );
    }
    if (data.containsKey('source_type')) {
      context.handle(
        _sourceTypeMeta,
        sourceType.isAcceptableOrUnknown(data['source_type']!, _sourceTypeMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  CachedMessage map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CachedMessage(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      segmentId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}segment_id'],
      )!,
      role: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}role'],
      )!,
      contentMd: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content_md'],
      )!,
      openuiDsl: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}openui_dsl'],
      ),
      toolTraceJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}tool_trace_json'],
      )!,
      quoteRefJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}quote_ref_json'],
      ),
      attachmentsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}attachments_json'],
      )!,
      sourceType: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_type'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
    );
  }

  @override
  $CachedMessagesTable createAlias(String alias) {
    return $CachedMessagesTable(attachedDatabase, alias);
  }
}

class CachedMessage extends DataClass implements Insertable<CachedMessage> {
  final int id;
  final int segmentId;
  final String role;
  final String contentMd;
  final String? openuiDsl;
  final String toolTraceJson;
  final String? quoteRefJson;
  final String attachmentsJson;
  final String sourceType;
  final String createdAt;
  const CachedMessage({
    required this.id,
    required this.segmentId,
    required this.role,
    required this.contentMd,
    this.openuiDsl,
    required this.toolTraceJson,
    this.quoteRefJson,
    required this.attachmentsJson,
    required this.sourceType,
    required this.createdAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['segment_id'] = Variable<int>(segmentId);
    map['role'] = Variable<String>(role);
    map['content_md'] = Variable<String>(contentMd);
    if (!nullToAbsent || openuiDsl != null) {
      map['openui_dsl'] = Variable<String>(openuiDsl);
    }
    map['tool_trace_json'] = Variable<String>(toolTraceJson);
    if (!nullToAbsent || quoteRefJson != null) {
      map['quote_ref_json'] = Variable<String>(quoteRefJson);
    }
    map['attachments_json'] = Variable<String>(attachmentsJson);
    map['source_type'] = Variable<String>(sourceType);
    map['created_at'] = Variable<String>(createdAt);
    return map;
  }

  CachedMessagesCompanion toCompanion(bool nullToAbsent) {
    return CachedMessagesCompanion(
      id: Value(id),
      segmentId: Value(segmentId),
      role: Value(role),
      contentMd: Value(contentMd),
      openuiDsl: openuiDsl == null && nullToAbsent
          ? const Value.absent()
          : Value(openuiDsl),
      toolTraceJson: Value(toolTraceJson),
      quoteRefJson: quoteRefJson == null && nullToAbsent
          ? const Value.absent()
          : Value(quoteRefJson),
      attachmentsJson: Value(attachmentsJson),
      sourceType: Value(sourceType),
      createdAt: Value(createdAt),
    );
  }

  factory CachedMessage.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CachedMessage(
      id: serializer.fromJson<int>(json['id']),
      segmentId: serializer.fromJson<int>(json['segmentId']),
      role: serializer.fromJson<String>(json['role']),
      contentMd: serializer.fromJson<String>(json['contentMd']),
      openuiDsl: serializer.fromJson<String?>(json['openuiDsl']),
      toolTraceJson: serializer.fromJson<String>(json['toolTraceJson']),
      quoteRefJson: serializer.fromJson<String?>(json['quoteRefJson']),
      attachmentsJson: serializer.fromJson<String>(json['attachmentsJson']),
      sourceType: serializer.fromJson<String>(json['sourceType']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'segmentId': serializer.toJson<int>(segmentId),
      'role': serializer.toJson<String>(role),
      'contentMd': serializer.toJson<String>(contentMd),
      'openuiDsl': serializer.toJson<String?>(openuiDsl),
      'toolTraceJson': serializer.toJson<String>(toolTraceJson),
      'quoteRefJson': serializer.toJson<String?>(quoteRefJson),
      'attachmentsJson': serializer.toJson<String>(attachmentsJson),
      'sourceType': serializer.toJson<String>(sourceType),
      'createdAt': serializer.toJson<String>(createdAt),
    };
  }

  CachedMessage copyWith({
    int? id,
    int? segmentId,
    String? role,
    String? contentMd,
    Value<String?> openuiDsl = const Value.absent(),
    String? toolTraceJson,
    Value<String?> quoteRefJson = const Value.absent(),
    String? attachmentsJson,
    String? sourceType,
    String? createdAt,
  }) => CachedMessage(
    id: id ?? this.id,
    segmentId: segmentId ?? this.segmentId,
    role: role ?? this.role,
    contentMd: contentMd ?? this.contentMd,
    openuiDsl: openuiDsl.present ? openuiDsl.value : this.openuiDsl,
    toolTraceJson: toolTraceJson ?? this.toolTraceJson,
    quoteRefJson: quoteRefJson.present ? quoteRefJson.value : this.quoteRefJson,
    attachmentsJson: attachmentsJson ?? this.attachmentsJson,
    sourceType: sourceType ?? this.sourceType,
    createdAt: createdAt ?? this.createdAt,
  );
  CachedMessage copyWithCompanion(CachedMessagesCompanion data) {
    return CachedMessage(
      id: data.id.present ? data.id.value : this.id,
      segmentId: data.segmentId.present ? data.segmentId.value : this.segmentId,
      role: data.role.present ? data.role.value : this.role,
      contentMd: data.contentMd.present ? data.contentMd.value : this.contentMd,
      openuiDsl: data.openuiDsl.present ? data.openuiDsl.value : this.openuiDsl,
      toolTraceJson: data.toolTraceJson.present
          ? data.toolTraceJson.value
          : this.toolTraceJson,
      quoteRefJson: data.quoteRefJson.present
          ? data.quoteRefJson.value
          : this.quoteRefJson,
      attachmentsJson: data.attachmentsJson.present
          ? data.attachmentsJson.value
          : this.attachmentsJson,
      sourceType: data.sourceType.present
          ? data.sourceType.value
          : this.sourceType,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CachedMessage(')
          ..write('id: $id, ')
          ..write('segmentId: $segmentId, ')
          ..write('role: $role, ')
          ..write('contentMd: $contentMd, ')
          ..write('openuiDsl: $openuiDsl, ')
          ..write('toolTraceJson: $toolTraceJson, ')
          ..write('quoteRefJson: $quoteRefJson, ')
          ..write('attachmentsJson: $attachmentsJson, ')
          ..write('sourceType: $sourceType, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    segmentId,
    role,
    contentMd,
    openuiDsl,
    toolTraceJson,
    quoteRefJson,
    attachmentsJson,
    sourceType,
    createdAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CachedMessage &&
          other.id == this.id &&
          other.segmentId == this.segmentId &&
          other.role == this.role &&
          other.contentMd == this.contentMd &&
          other.openuiDsl == this.openuiDsl &&
          other.toolTraceJson == this.toolTraceJson &&
          other.quoteRefJson == this.quoteRefJson &&
          other.attachmentsJson == this.attachmentsJson &&
          other.sourceType == this.sourceType &&
          other.createdAt == this.createdAt);
}

class CachedMessagesCompanion extends UpdateCompanion<CachedMessage> {
  final Value<int> id;
  final Value<int> segmentId;
  final Value<String> role;
  final Value<String> contentMd;
  final Value<String?> openuiDsl;
  final Value<String> toolTraceJson;
  final Value<String?> quoteRefJson;
  final Value<String> attachmentsJson;
  final Value<String> sourceType;
  final Value<String> createdAt;
  const CachedMessagesCompanion({
    this.id = const Value.absent(),
    this.segmentId = const Value.absent(),
    this.role = const Value.absent(),
    this.contentMd = const Value.absent(),
    this.openuiDsl = const Value.absent(),
    this.toolTraceJson = const Value.absent(),
    this.quoteRefJson = const Value.absent(),
    this.attachmentsJson = const Value.absent(),
    this.sourceType = const Value.absent(),
    this.createdAt = const Value.absent(),
  });
  CachedMessagesCompanion.insert({
    this.id = const Value.absent(),
    required int segmentId,
    required String role,
    required String contentMd,
    this.openuiDsl = const Value.absent(),
    this.toolTraceJson = const Value.absent(),
    this.quoteRefJson = const Value.absent(),
    this.attachmentsJson = const Value.absent(),
    this.sourceType = const Value.absent(),
    required String createdAt,
  }) : segmentId = Value(segmentId),
       role = Value(role),
       contentMd = Value(contentMd),
       createdAt = Value(createdAt);
  static Insertable<CachedMessage> custom({
    Expression<int>? id,
    Expression<int>? segmentId,
    Expression<String>? role,
    Expression<String>? contentMd,
    Expression<String>? openuiDsl,
    Expression<String>? toolTraceJson,
    Expression<String>? quoteRefJson,
    Expression<String>? attachmentsJson,
    Expression<String>? sourceType,
    Expression<String>? createdAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (segmentId != null) 'segment_id': segmentId,
      if (role != null) 'role': role,
      if (contentMd != null) 'content_md': contentMd,
      if (openuiDsl != null) 'openui_dsl': openuiDsl,
      if (toolTraceJson != null) 'tool_trace_json': toolTraceJson,
      if (quoteRefJson != null) 'quote_ref_json': quoteRefJson,
      if (attachmentsJson != null) 'attachments_json': attachmentsJson,
      if (sourceType != null) 'source_type': sourceType,
      if (createdAt != null) 'created_at': createdAt,
    });
  }

  CachedMessagesCompanion copyWith({
    Value<int>? id,
    Value<int>? segmentId,
    Value<String>? role,
    Value<String>? contentMd,
    Value<String?>? openuiDsl,
    Value<String>? toolTraceJson,
    Value<String?>? quoteRefJson,
    Value<String>? attachmentsJson,
    Value<String>? sourceType,
    Value<String>? createdAt,
  }) {
    return CachedMessagesCompanion(
      id: id ?? this.id,
      segmentId: segmentId ?? this.segmentId,
      role: role ?? this.role,
      contentMd: contentMd ?? this.contentMd,
      openuiDsl: openuiDsl ?? this.openuiDsl,
      toolTraceJson: toolTraceJson ?? this.toolTraceJson,
      quoteRefJson: quoteRefJson ?? this.quoteRefJson,
      attachmentsJson: attachmentsJson ?? this.attachmentsJson,
      sourceType: sourceType ?? this.sourceType,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (segmentId.present) {
      map['segment_id'] = Variable<int>(segmentId.value);
    }
    if (role.present) {
      map['role'] = Variable<String>(role.value);
    }
    if (contentMd.present) {
      map['content_md'] = Variable<String>(contentMd.value);
    }
    if (openuiDsl.present) {
      map['openui_dsl'] = Variable<String>(openuiDsl.value);
    }
    if (toolTraceJson.present) {
      map['tool_trace_json'] = Variable<String>(toolTraceJson.value);
    }
    if (quoteRefJson.present) {
      map['quote_ref_json'] = Variable<String>(quoteRefJson.value);
    }
    if (attachmentsJson.present) {
      map['attachments_json'] = Variable<String>(attachmentsJson.value);
    }
    if (sourceType.present) {
      map['source_type'] = Variable<String>(sourceType.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CachedMessagesCompanion(')
          ..write('id: $id, ')
          ..write('segmentId: $segmentId, ')
          ..write('role: $role, ')
          ..write('contentMd: $contentMd, ')
          ..write('openuiDsl: $openuiDsl, ')
          ..write('toolTraceJson: $toolTraceJson, ')
          ..write('quoteRefJson: $quoteRefJson, ')
          ..write('attachmentsJson: $attachmentsJson, ')
          ..write('sourceType: $sourceType, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }
}

class $CachedFeedsTable extends CachedFeeds
    with TableInfo<$CachedFeedsTable, CachedFeed> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CachedFeedsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _summaryMeta = const VerificationMeta(
    'summary',
  );
  @override
  late final GeneratedColumn<String> summary = GeneratedColumn<String>(
    'summary',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _contentMdMeta = const VerificationMeta(
    'contentMd',
  );
  @override
  late final GeneratedColumn<String> contentMd = GeneratedColumn<String>(
    'content_md',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _openuiDslMeta = const VerificationMeta(
    'openuiDsl',
  );
  @override
  late final GeneratedColumn<String> openuiDsl = GeneratedColumn<String>(
    'openui_dsl',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sourceTagMeta = const VerificationMeta(
    'sourceTag',
  );
  @override
  late final GeneratedColumn<String> sourceTag = GeneratedColumn<String>(
    'source_tag',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('agent'),
  );
  static const VerificationMeta _priorityMeta = const VerificationMeta(
    'priority',
  );
  @override
  late final GeneratedColumn<String> priority = GeneratedColumn<String>(
    'priority',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('normal'),
  );
  static const VerificationMeta _isReadMeta = const VerificationMeta('isRead');
  @override
  late final GeneratedColumn<bool> isRead = GeneratedColumn<bool>(
    'is_read',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_read" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _isStarredMeta = const VerificationMeta(
    'isStarred',
  );
  @override
  late final GeneratedColumn<bool> isStarred = GeneratedColumn<bool>(
    'is_starred',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_starred" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _isArchivedMeta = const VerificationMeta(
    'isArchived',
  );
  @override
  late final GeneratedColumn<bool> isArchived = GeneratedColumn<bool>(
    'is_archived',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_archived" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    title,
    summary,
    contentMd,
    openuiDsl,
    sourceTag,
    priority,
    isRead,
    isStarred,
    isArchived,
    createdAt,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cached_feeds';
  @override
  VerificationContext validateIntegrity(
    Insertable<CachedFeed> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('summary')) {
      context.handle(
        _summaryMeta,
        summary.isAcceptableOrUnknown(data['summary']!, _summaryMeta),
      );
    }
    if (data.containsKey('content_md')) {
      context.handle(
        _contentMdMeta,
        contentMd.isAcceptableOrUnknown(data['content_md']!, _contentMdMeta),
      );
    }
    if (data.containsKey('openui_dsl')) {
      context.handle(
        _openuiDslMeta,
        openuiDsl.isAcceptableOrUnknown(data['openui_dsl']!, _openuiDslMeta),
      );
    }
    if (data.containsKey('source_tag')) {
      context.handle(
        _sourceTagMeta,
        sourceTag.isAcceptableOrUnknown(data['source_tag']!, _sourceTagMeta),
      );
    }
    if (data.containsKey('priority')) {
      context.handle(
        _priorityMeta,
        priority.isAcceptableOrUnknown(data['priority']!, _priorityMeta),
      );
    }
    if (data.containsKey('is_read')) {
      context.handle(
        _isReadMeta,
        isRead.isAcceptableOrUnknown(data['is_read']!, _isReadMeta),
      );
    }
    if (data.containsKey('is_starred')) {
      context.handle(
        _isStarredMeta,
        isStarred.isAcceptableOrUnknown(data['is_starred']!, _isStarredMeta),
      );
    }
    if (data.containsKey('is_archived')) {
      context.handle(
        _isArchivedMeta,
        isArchived.isAcceptableOrUnknown(data['is_archived']!, _isArchivedMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  CachedFeed map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CachedFeed(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      summary: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}summary'],
      )!,
      contentMd: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content_md'],
      )!,
      openuiDsl: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}openui_dsl'],
      ),
      sourceTag: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_tag'],
      )!,
      priority: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}priority'],
      )!,
      isRead: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_read'],
      )!,
      isStarred: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_starred'],
      )!,
      isArchived: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_archived'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $CachedFeedsTable createAlias(String alias) {
    return $CachedFeedsTable(attachedDatabase, alias);
  }
}

class CachedFeed extends DataClass implements Insertable<CachedFeed> {
  final int id;
  final String title;
  final String summary;
  final String contentMd;
  final String? openuiDsl;
  final String sourceTag;
  final String priority;
  final bool isRead;
  final bool isStarred;
  final bool isArchived;
  final String createdAt;
  final String updatedAt;
  const CachedFeed({
    required this.id,
    required this.title,
    required this.summary,
    required this.contentMd,
    this.openuiDsl,
    required this.sourceTag,
    required this.priority,
    required this.isRead,
    required this.isStarred,
    required this.isArchived,
    required this.createdAt,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['title'] = Variable<String>(title);
    map['summary'] = Variable<String>(summary);
    map['content_md'] = Variable<String>(contentMd);
    if (!nullToAbsent || openuiDsl != null) {
      map['openui_dsl'] = Variable<String>(openuiDsl);
    }
    map['source_tag'] = Variable<String>(sourceTag);
    map['priority'] = Variable<String>(priority);
    map['is_read'] = Variable<bool>(isRead);
    map['is_starred'] = Variable<bool>(isStarred);
    map['is_archived'] = Variable<bool>(isArchived);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    return map;
  }

  CachedFeedsCompanion toCompanion(bool nullToAbsent) {
    return CachedFeedsCompanion(
      id: Value(id),
      title: Value(title),
      summary: Value(summary),
      contentMd: Value(contentMd),
      openuiDsl: openuiDsl == null && nullToAbsent
          ? const Value.absent()
          : Value(openuiDsl),
      sourceTag: Value(sourceTag),
      priority: Value(priority),
      isRead: Value(isRead),
      isStarred: Value(isStarred),
      isArchived: Value(isArchived),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
    );
  }

  factory CachedFeed.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CachedFeed(
      id: serializer.fromJson<int>(json['id']),
      title: serializer.fromJson<String>(json['title']),
      summary: serializer.fromJson<String>(json['summary']),
      contentMd: serializer.fromJson<String>(json['contentMd']),
      openuiDsl: serializer.fromJson<String?>(json['openuiDsl']),
      sourceTag: serializer.fromJson<String>(json['sourceTag']),
      priority: serializer.fromJson<String>(json['priority']),
      isRead: serializer.fromJson<bool>(json['isRead']),
      isStarred: serializer.fromJson<bool>(json['isStarred']),
      isArchived: serializer.fromJson<bool>(json['isArchived']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'title': serializer.toJson<String>(title),
      'summary': serializer.toJson<String>(summary),
      'contentMd': serializer.toJson<String>(contentMd),
      'openuiDsl': serializer.toJson<String?>(openuiDsl),
      'sourceTag': serializer.toJson<String>(sourceTag),
      'priority': serializer.toJson<String>(priority),
      'isRead': serializer.toJson<bool>(isRead),
      'isStarred': serializer.toJson<bool>(isStarred),
      'isArchived': serializer.toJson<bool>(isArchived),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
    };
  }

  CachedFeed copyWith({
    int? id,
    String? title,
    String? summary,
    String? contentMd,
    Value<String?> openuiDsl = const Value.absent(),
    String? sourceTag,
    String? priority,
    bool? isRead,
    bool? isStarred,
    bool? isArchived,
    String? createdAt,
    String? updatedAt,
  }) => CachedFeed(
    id: id ?? this.id,
    title: title ?? this.title,
    summary: summary ?? this.summary,
    contentMd: contentMd ?? this.contentMd,
    openuiDsl: openuiDsl.present ? openuiDsl.value : this.openuiDsl,
    sourceTag: sourceTag ?? this.sourceTag,
    priority: priority ?? this.priority,
    isRead: isRead ?? this.isRead,
    isStarred: isStarred ?? this.isStarred,
    isArchived: isArchived ?? this.isArchived,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  CachedFeed copyWithCompanion(CachedFeedsCompanion data) {
    return CachedFeed(
      id: data.id.present ? data.id.value : this.id,
      title: data.title.present ? data.title.value : this.title,
      summary: data.summary.present ? data.summary.value : this.summary,
      contentMd: data.contentMd.present ? data.contentMd.value : this.contentMd,
      openuiDsl: data.openuiDsl.present ? data.openuiDsl.value : this.openuiDsl,
      sourceTag: data.sourceTag.present ? data.sourceTag.value : this.sourceTag,
      priority: data.priority.present ? data.priority.value : this.priority,
      isRead: data.isRead.present ? data.isRead.value : this.isRead,
      isStarred: data.isStarred.present ? data.isStarred.value : this.isStarred,
      isArchived: data.isArchived.present
          ? data.isArchived.value
          : this.isArchived,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CachedFeed(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('summary: $summary, ')
          ..write('contentMd: $contentMd, ')
          ..write('openuiDsl: $openuiDsl, ')
          ..write('sourceTag: $sourceTag, ')
          ..write('priority: $priority, ')
          ..write('isRead: $isRead, ')
          ..write('isStarred: $isStarred, ')
          ..write('isArchived: $isArchived, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    summary,
    contentMd,
    openuiDsl,
    sourceTag,
    priority,
    isRead,
    isStarred,
    isArchived,
    createdAt,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CachedFeed &&
          other.id == this.id &&
          other.title == this.title &&
          other.summary == this.summary &&
          other.contentMd == this.contentMd &&
          other.openuiDsl == this.openuiDsl &&
          other.sourceTag == this.sourceTag &&
          other.priority == this.priority &&
          other.isRead == this.isRead &&
          other.isStarred == this.isStarred &&
          other.isArchived == this.isArchived &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt);
}

class CachedFeedsCompanion extends UpdateCompanion<CachedFeed> {
  final Value<int> id;
  final Value<String> title;
  final Value<String> summary;
  final Value<String> contentMd;
  final Value<String?> openuiDsl;
  final Value<String> sourceTag;
  final Value<String> priority;
  final Value<bool> isRead;
  final Value<bool> isStarred;
  final Value<bool> isArchived;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  const CachedFeedsCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.summary = const Value.absent(),
    this.contentMd = const Value.absent(),
    this.openuiDsl = const Value.absent(),
    this.sourceTag = const Value.absent(),
    this.priority = const Value.absent(),
    this.isRead = const Value.absent(),
    this.isStarred = const Value.absent(),
    this.isArchived = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
  });
  CachedFeedsCompanion.insert({
    this.id = const Value.absent(),
    required String title,
    this.summary = const Value.absent(),
    this.contentMd = const Value.absent(),
    this.openuiDsl = const Value.absent(),
    this.sourceTag = const Value.absent(),
    this.priority = const Value.absent(),
    this.isRead = const Value.absent(),
    this.isStarred = const Value.absent(),
    this.isArchived = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
  }) : title = Value(title);
  static Insertable<CachedFeed> custom({
    Expression<int>? id,
    Expression<String>? title,
    Expression<String>? summary,
    Expression<String>? contentMd,
    Expression<String>? openuiDsl,
    Expression<String>? sourceTag,
    Expression<String>? priority,
    Expression<bool>? isRead,
    Expression<bool>? isStarred,
    Expression<bool>? isArchived,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (summary != null) 'summary': summary,
      if (contentMd != null) 'content_md': contentMd,
      if (openuiDsl != null) 'openui_dsl': openuiDsl,
      if (sourceTag != null) 'source_tag': sourceTag,
      if (priority != null) 'priority': priority,
      if (isRead != null) 'is_read': isRead,
      if (isStarred != null) 'is_starred': isStarred,
      if (isArchived != null) 'is_archived': isArchived,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
    });
  }

  CachedFeedsCompanion copyWith({
    Value<int>? id,
    Value<String>? title,
    Value<String>? summary,
    Value<String>? contentMd,
    Value<String?>? openuiDsl,
    Value<String>? sourceTag,
    Value<String>? priority,
    Value<bool>? isRead,
    Value<bool>? isStarred,
    Value<bool>? isArchived,
    Value<String>? createdAt,
    Value<String>? updatedAt,
  }) {
    return CachedFeedsCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      summary: summary ?? this.summary,
      contentMd: contentMd ?? this.contentMd,
      openuiDsl: openuiDsl ?? this.openuiDsl,
      sourceTag: sourceTag ?? this.sourceTag,
      priority: priority ?? this.priority,
      isRead: isRead ?? this.isRead,
      isStarred: isStarred ?? this.isStarred,
      isArchived: isArchived ?? this.isArchived,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (summary.present) {
      map['summary'] = Variable<String>(summary.value);
    }
    if (contentMd.present) {
      map['content_md'] = Variable<String>(contentMd.value);
    }
    if (openuiDsl.present) {
      map['openui_dsl'] = Variable<String>(openuiDsl.value);
    }
    if (sourceTag.present) {
      map['source_tag'] = Variable<String>(sourceTag.value);
    }
    if (priority.present) {
      map['priority'] = Variable<String>(priority.value);
    }
    if (isRead.present) {
      map['is_read'] = Variable<bool>(isRead.value);
    }
    if (isStarred.present) {
      map['is_starred'] = Variable<bool>(isStarred.value);
    }
    if (isArchived.present) {
      map['is_archived'] = Variable<bool>(isArchived.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CachedFeedsCompanion(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('summary: $summary, ')
          ..write('contentMd: $contentMd, ')
          ..write('openuiDsl: $openuiDsl, ')
          ..write('sourceTag: $sourceTag, ')
          ..write('priority: $priority, ')
          ..write('isRead: $isRead, ')
          ..write('isStarred: $isStarred, ')
          ..write('isArchived: $isArchived, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }
}

class $CachedMetaTable extends CachedMeta
    with TableInfo<$CachedMetaTable, CachedMetaData> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CachedMetaTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
    'key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _valueMeta = const VerificationMeta('value');
  @override
  late final GeneratedColumn<String> value = GeneratedColumn<String>(
    'value',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [key, value];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cached_meta';
  @override
  VerificationContext validateIntegrity(
    Insertable<CachedMetaData> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('key')) {
      context.handle(
        _keyMeta,
        key.isAcceptableOrUnknown(data['key']!, _keyMeta),
      );
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('value')) {
      context.handle(
        _valueMeta,
        value.isAcceptableOrUnknown(data['value']!, _valueMeta),
      );
    } else if (isInserting) {
      context.missing(_valueMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {key};
  @override
  CachedMetaData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CachedMetaData(
      key: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key'],
      )!,
      value: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}value'],
      )!,
    );
  }

  @override
  $CachedMetaTable createAlias(String alias) {
    return $CachedMetaTable(attachedDatabase, alias);
  }
}

class CachedMetaData extends DataClass implements Insertable<CachedMetaData> {
  final String key;
  final String value;
  const CachedMetaData({required this.key, required this.value});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['key'] = Variable<String>(key);
    map['value'] = Variable<String>(value);
    return map;
  }

  CachedMetaCompanion toCompanion(bool nullToAbsent) {
    return CachedMetaCompanion(key: Value(key), value: Value(value));
  }

  factory CachedMetaData.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CachedMetaData(
      key: serializer.fromJson<String>(json['key']),
      value: serializer.fromJson<String>(json['value']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'key': serializer.toJson<String>(key),
      'value': serializer.toJson<String>(value),
    };
  }

  CachedMetaData copyWith({String? key, String? value}) =>
      CachedMetaData(key: key ?? this.key, value: value ?? this.value);
  CachedMetaData copyWithCompanion(CachedMetaCompanion data) {
    return CachedMetaData(
      key: data.key.present ? data.key.value : this.key,
      value: data.value.present ? data.value.value : this.value,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CachedMetaData(')
          ..write('key: $key, ')
          ..write('value: $value')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(key, value);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CachedMetaData &&
          other.key == this.key &&
          other.value == this.value);
}

class CachedMetaCompanion extends UpdateCompanion<CachedMetaData> {
  final Value<String> key;
  final Value<String> value;
  final Value<int> rowid;
  const CachedMetaCompanion({
    this.key = const Value.absent(),
    this.value = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CachedMetaCompanion.insert({
    required String key,
    required String value,
    this.rowid = const Value.absent(),
  }) : key = Value(key),
       value = Value(value);
  static Insertable<CachedMetaData> custom({
    Expression<String>? key,
    Expression<String>? value,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (key != null) 'key': key,
      if (value != null) 'value': value,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CachedMetaCompanion copyWith({
    Value<String>? key,
    Value<String>? value,
    Value<int>? rowid,
  }) {
    return CachedMetaCompanion(
      key: key ?? this.key,
      value: value ?? this.value,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (value.present) {
      map['value'] = Variable<String>(value.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CachedMetaCompanion(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  $AppDatabaseManager get managers => $AppDatabaseManager(this);
  late final $CachedMessagesTable cachedMessages = $CachedMessagesTable(this);
  late final $CachedFeedsTable cachedFeeds = $CachedFeedsTable(this);
  late final $CachedMetaTable cachedMeta = $CachedMetaTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    cachedMessages,
    cachedFeeds,
    cachedMeta,
  ];
}

typedef $$CachedMessagesTableCreateCompanionBuilder =
    CachedMessagesCompanion Function({
      Value<int> id,
      required int segmentId,
      required String role,
      required String contentMd,
      Value<String?> openuiDsl,
      Value<String> toolTraceJson,
      Value<String?> quoteRefJson,
      Value<String> attachmentsJson,
      Value<String> sourceType,
      required String createdAt,
    });
typedef $$CachedMessagesTableUpdateCompanionBuilder =
    CachedMessagesCompanion Function({
      Value<int> id,
      Value<int> segmentId,
      Value<String> role,
      Value<String> contentMd,
      Value<String?> openuiDsl,
      Value<String> toolTraceJson,
      Value<String?> quoteRefJson,
      Value<String> attachmentsJson,
      Value<String> sourceType,
      Value<String> createdAt,
    });

class $$CachedMessagesTableFilterComposer
    extends Composer<_$AppDatabase, $CachedMessagesTable> {
  $$CachedMessagesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get segmentId => $composableBuilder(
    column: $table.segmentId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get role => $composableBuilder(
    column: $table.role,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get contentMd => $composableBuilder(
    column: $table.contentMd,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get openuiDsl => $composableBuilder(
    column: $table.openuiDsl,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get toolTraceJson => $composableBuilder(
    column: $table.toolTraceJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get quoteRefJson => $composableBuilder(
    column: $table.quoteRefJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get attachmentsJson => $composableBuilder(
    column: $table.attachmentsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourceType => $composableBuilder(
    column: $table.sourceType,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$CachedMessagesTableOrderingComposer
    extends Composer<_$AppDatabase, $CachedMessagesTable> {
  $$CachedMessagesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get segmentId => $composableBuilder(
    column: $table.segmentId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get role => $composableBuilder(
    column: $table.role,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get contentMd => $composableBuilder(
    column: $table.contentMd,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get openuiDsl => $composableBuilder(
    column: $table.openuiDsl,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get toolTraceJson => $composableBuilder(
    column: $table.toolTraceJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get quoteRefJson => $composableBuilder(
    column: $table.quoteRefJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get attachmentsJson => $composableBuilder(
    column: $table.attachmentsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourceType => $composableBuilder(
    column: $table.sourceType,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$CachedMessagesTableAnnotationComposer
    extends Composer<_$AppDatabase, $CachedMessagesTable> {
  $$CachedMessagesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get segmentId =>
      $composableBuilder(column: $table.segmentId, builder: (column) => column);

  GeneratedColumn<String> get role =>
      $composableBuilder(column: $table.role, builder: (column) => column);

  GeneratedColumn<String> get contentMd =>
      $composableBuilder(column: $table.contentMd, builder: (column) => column);

  GeneratedColumn<String> get openuiDsl =>
      $composableBuilder(column: $table.openuiDsl, builder: (column) => column);

  GeneratedColumn<String> get toolTraceJson => $composableBuilder(
    column: $table.toolTraceJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get quoteRefJson => $composableBuilder(
    column: $table.quoteRefJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get attachmentsJson => $composableBuilder(
    column: $table.attachmentsJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get sourceType => $composableBuilder(
    column: $table.sourceType,
    builder: (column) => column,
  );

  GeneratedColumn<String> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);
}

class $$CachedMessagesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $CachedMessagesTable,
          CachedMessage,
          $$CachedMessagesTableFilterComposer,
          $$CachedMessagesTableOrderingComposer,
          $$CachedMessagesTableAnnotationComposer,
          $$CachedMessagesTableCreateCompanionBuilder,
          $$CachedMessagesTableUpdateCompanionBuilder,
          (
            CachedMessage,
            BaseReferences<_$AppDatabase, $CachedMessagesTable, CachedMessage>,
          ),
          CachedMessage,
          PrefetchHooks Function()
        > {
  $$CachedMessagesTableTableManager(
    _$AppDatabase db,
    $CachedMessagesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CachedMessagesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CachedMessagesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CachedMessagesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> segmentId = const Value.absent(),
                Value<String> role = const Value.absent(),
                Value<String> contentMd = const Value.absent(),
                Value<String?> openuiDsl = const Value.absent(),
                Value<String> toolTraceJson = const Value.absent(),
                Value<String?> quoteRefJson = const Value.absent(),
                Value<String> attachmentsJson = const Value.absent(),
                Value<String> sourceType = const Value.absent(),
                Value<String> createdAt = const Value.absent(),
              }) => CachedMessagesCompanion(
                id: id,
                segmentId: segmentId,
                role: role,
                contentMd: contentMd,
                openuiDsl: openuiDsl,
                toolTraceJson: toolTraceJson,
                quoteRefJson: quoteRefJson,
                attachmentsJson: attachmentsJson,
                sourceType: sourceType,
                createdAt: createdAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int segmentId,
                required String role,
                required String contentMd,
                Value<String?> openuiDsl = const Value.absent(),
                Value<String> toolTraceJson = const Value.absent(),
                Value<String?> quoteRefJson = const Value.absent(),
                Value<String> attachmentsJson = const Value.absent(),
                Value<String> sourceType = const Value.absent(),
                required String createdAt,
              }) => CachedMessagesCompanion.insert(
                id: id,
                segmentId: segmentId,
                role: role,
                contentMd: contentMd,
                openuiDsl: openuiDsl,
                toolTraceJson: toolTraceJson,
                quoteRefJson: quoteRefJson,
                attachmentsJson: attachmentsJson,
                sourceType: sourceType,
                createdAt: createdAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$CachedMessagesTable, CachedMessage>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $CachedMessagesTable,
                    CachedMessage
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$CachedMessagesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $CachedMessagesTable,
      CachedMessage,
      $$CachedMessagesTableFilterComposer,
      $$CachedMessagesTableOrderingComposer,
      $$CachedMessagesTableAnnotationComposer,
      $$CachedMessagesTableCreateCompanionBuilder,
      $$CachedMessagesTableUpdateCompanionBuilder,
      (
        CachedMessage,
        BaseReferences<_$AppDatabase, $CachedMessagesTable, CachedMessage>,
      ),
      CachedMessage,
      PrefetchHooks Function()
    >;
typedef $$CachedFeedsTableCreateCompanionBuilder =
    CachedFeedsCompanion Function({
      Value<int> id,
      required String title,
      Value<String> summary,
      Value<String> contentMd,
      Value<String?> openuiDsl,
      Value<String> sourceTag,
      Value<String> priority,
      Value<bool> isRead,
      Value<bool> isStarred,
      Value<bool> isArchived,
      Value<String> createdAt,
      Value<String> updatedAt,
    });
typedef $$CachedFeedsTableUpdateCompanionBuilder =
    CachedFeedsCompanion Function({
      Value<int> id,
      Value<String> title,
      Value<String> summary,
      Value<String> contentMd,
      Value<String?> openuiDsl,
      Value<String> sourceTag,
      Value<String> priority,
      Value<bool> isRead,
      Value<bool> isStarred,
      Value<bool> isArchived,
      Value<String> createdAt,
      Value<String> updatedAt,
    });

class $$CachedFeedsTableFilterComposer
    extends Composer<_$AppDatabase, $CachedFeedsTable> {
  $$CachedFeedsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get summary => $composableBuilder(
    column: $table.summary,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get contentMd => $composableBuilder(
    column: $table.contentMd,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get openuiDsl => $composableBuilder(
    column: $table.openuiDsl,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourceTag => $composableBuilder(
    column: $table.sourceTag,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get priority => $composableBuilder(
    column: $table.priority,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isRead => $composableBuilder(
    column: $table.isRead,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isStarred => $composableBuilder(
    column: $table.isStarred,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isArchived => $composableBuilder(
    column: $table.isArchived,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$CachedFeedsTableOrderingComposer
    extends Composer<_$AppDatabase, $CachedFeedsTable> {
  $$CachedFeedsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get summary => $composableBuilder(
    column: $table.summary,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get contentMd => $composableBuilder(
    column: $table.contentMd,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get openuiDsl => $composableBuilder(
    column: $table.openuiDsl,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourceTag => $composableBuilder(
    column: $table.sourceTag,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get priority => $composableBuilder(
    column: $table.priority,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isRead => $composableBuilder(
    column: $table.isRead,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isStarred => $composableBuilder(
    column: $table.isStarred,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isArchived => $composableBuilder(
    column: $table.isArchived,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$CachedFeedsTableAnnotationComposer
    extends Composer<_$AppDatabase, $CachedFeedsTable> {
  $$CachedFeedsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get summary =>
      $composableBuilder(column: $table.summary, builder: (column) => column);

  GeneratedColumn<String> get contentMd =>
      $composableBuilder(column: $table.contentMd, builder: (column) => column);

  GeneratedColumn<String> get openuiDsl =>
      $composableBuilder(column: $table.openuiDsl, builder: (column) => column);

  GeneratedColumn<String> get sourceTag =>
      $composableBuilder(column: $table.sourceTag, builder: (column) => column);

  GeneratedColumn<String> get priority =>
      $composableBuilder(column: $table.priority, builder: (column) => column);

  GeneratedColumn<bool> get isRead =>
      $composableBuilder(column: $table.isRead, builder: (column) => column);

  GeneratedColumn<bool> get isStarred =>
      $composableBuilder(column: $table.isStarred, builder: (column) => column);

  GeneratedColumn<bool> get isArchived => $composableBuilder(
    column: $table.isArchived,
    builder: (column) => column,
  );

  GeneratedColumn<String> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<String> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$CachedFeedsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $CachedFeedsTable,
          CachedFeed,
          $$CachedFeedsTableFilterComposer,
          $$CachedFeedsTableOrderingComposer,
          $$CachedFeedsTableAnnotationComposer,
          $$CachedFeedsTableCreateCompanionBuilder,
          $$CachedFeedsTableUpdateCompanionBuilder,
          (
            CachedFeed,
            BaseReferences<_$AppDatabase, $CachedFeedsTable, CachedFeed>,
          ),
          CachedFeed,
          PrefetchHooks Function()
        > {
  $$CachedFeedsTableTableManager(_$AppDatabase db, $CachedFeedsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CachedFeedsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CachedFeedsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CachedFeedsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> summary = const Value.absent(),
                Value<String> contentMd = const Value.absent(),
                Value<String?> openuiDsl = const Value.absent(),
                Value<String> sourceTag = const Value.absent(),
                Value<String> priority = const Value.absent(),
                Value<bool> isRead = const Value.absent(),
                Value<bool> isStarred = const Value.absent(),
                Value<bool> isArchived = const Value.absent(),
                Value<String> createdAt = const Value.absent(),
                Value<String> updatedAt = const Value.absent(),
              }) => CachedFeedsCompanion(
                id: id,
                title: title,
                summary: summary,
                contentMd: contentMd,
                openuiDsl: openuiDsl,
                sourceTag: sourceTag,
                priority: priority,
                isRead: isRead,
                isStarred: isStarred,
                isArchived: isArchived,
                createdAt: createdAt,
                updatedAt: updatedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String title,
                Value<String> summary = const Value.absent(),
                Value<String> contentMd = const Value.absent(),
                Value<String?> openuiDsl = const Value.absent(),
                Value<String> sourceTag = const Value.absent(),
                Value<String> priority = const Value.absent(),
                Value<bool> isRead = const Value.absent(),
                Value<bool> isStarred = const Value.absent(),
                Value<bool> isArchived = const Value.absent(),
                Value<String> createdAt = const Value.absent(),
                Value<String> updatedAt = const Value.absent(),
              }) => CachedFeedsCompanion.insert(
                id: id,
                title: title,
                summary: summary,
                contentMd: contentMd,
                openuiDsl: openuiDsl,
                sourceTag: sourceTag,
                priority: priority,
                isRead: isRead,
                isStarred: isStarred,
                isArchived: isArchived,
                createdAt: createdAt,
                updatedAt: updatedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$CachedFeedsTable, CachedFeed>(table),
                  BaseReferences<_$AppDatabase, $CachedFeedsTable, CachedFeed>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$CachedFeedsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $CachedFeedsTable,
      CachedFeed,
      $$CachedFeedsTableFilterComposer,
      $$CachedFeedsTableOrderingComposer,
      $$CachedFeedsTableAnnotationComposer,
      $$CachedFeedsTableCreateCompanionBuilder,
      $$CachedFeedsTableUpdateCompanionBuilder,
      (
        CachedFeed,
        BaseReferences<_$AppDatabase, $CachedFeedsTable, CachedFeed>,
      ),
      CachedFeed,
      PrefetchHooks Function()
    >;
typedef $$CachedMetaTableCreateCompanionBuilder = CachedMetaCompanion Function({
  required String key,
  required String value,
  Value<int> rowid,
});
typedef $$CachedMetaTableUpdateCompanionBuilder = CachedMetaCompanion Function({
  Value<String> key,
  Value<String> value,
  Value<int> rowid,
});

class $$CachedMetaTableFilterComposer
    extends Composer<_$AppDatabase, $CachedMetaTable> {
  $$CachedMetaTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnFilters(column),
  );
}

class $$CachedMetaTableOrderingComposer
    extends Composer<_$AppDatabase, $CachedMetaTable> {
  $$CachedMetaTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$CachedMetaTableAnnotationComposer
    extends Composer<_$AppDatabase, $CachedMetaTable> {
  $$CachedMetaTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get key =>
      $composableBuilder(column: $table.key, builder: (column) => column);

  GeneratedColumn<String> get value =>
      $composableBuilder(column: $table.value, builder: (column) => column);
}

class $$CachedMetaTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $CachedMetaTable,
          CachedMetaData,
          $$CachedMetaTableFilterComposer,
          $$CachedMetaTableOrderingComposer,
          $$CachedMetaTableAnnotationComposer,
          $$CachedMetaTableCreateCompanionBuilder,
          $$CachedMetaTableUpdateCompanionBuilder,
          (
            CachedMetaData,
            BaseReferences<_$AppDatabase, $CachedMetaTable, CachedMetaData>,
          ),
          CachedMetaData,
          PrefetchHooks Function()
        > {
  $$CachedMetaTableTableManager(_$AppDatabase db, $CachedMetaTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CachedMetaTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CachedMetaTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CachedMetaTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> key = const Value.absent(),
            Value<String> value = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) => CachedMetaCompanion(key: key, value: value, rowid: rowid),
          createCompanionCallback:
              ({
                required String key,
                required String value,
                Value<int> rowid = const Value.absent(),
              }) => CachedMetaCompanion.insert(
                key: key,
                value: value,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$CachedMetaTable, CachedMetaData>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $CachedMetaTable,
                    CachedMetaData
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$CachedMetaTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $CachedMetaTable,
      CachedMetaData,
      $$CachedMetaTableFilterComposer,
      $$CachedMetaTableOrderingComposer,
      $$CachedMetaTableAnnotationComposer,
      $$CachedMetaTableCreateCompanionBuilder,
      $$CachedMetaTableUpdateCompanionBuilder,
      (
        CachedMetaData,
        BaseReferences<_$AppDatabase, $CachedMetaTable, CachedMetaData>,
      ),
      CachedMetaData,
      PrefetchHooks Function()
    >;

class $AppDatabaseManager {
  final _$AppDatabase _db;
  $AppDatabaseManager(this._db);
  $$CachedMessagesTableTableManager get cachedMessages =>
      $$CachedMessagesTableTableManager(_db, _db.cachedMessages);
  $$CachedFeedsTableTableManager get cachedFeeds =>
      $$CachedFeedsTableTableManager(_db, _db.cachedFeeds);
  $$CachedMetaTableTableManager get cachedMeta =>
      $$CachedMetaTableTableManager(_db, _db.cachedMeta);
}
