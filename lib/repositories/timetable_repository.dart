import "package:dio/dio.dart";
import "package:otlplus/constants/url.dart";
import "package:otlplus/models/custom_block.dart";
import "package:otlplus/models/timetable.dart";

class TimetableCollection {
  TimetableCollection({
    required List<TimetableListItem> summaries,
    required List<Timetable> timetables,
    Set<int>? loadedTimetableIds,
  }) : summaries = List<TimetableListItem>.unmodifiable(summaries),
       timetables = List<Timetable>.unmodifiable(timetables),
       loadedTimetableIds = Set<int>.unmodifiable(
         loadedTimetableIds ?? timetables.map((timetable) => timetable.id),
       );

  final List<TimetableListItem> summaries;
  final List<Timetable> timetables;
  final Set<int> loadedTimetableIds;
}

class TimetableRepository {
  TimetableRepository(this._dio);

  final Dio _dio;

  Future<TimetableCollection> fetchBySemester(int year, int semester) async {
    _validateYear(year);
    _validateSemester(semester);

    final response = await _dio.get<Map<String, dynamic>>(
      API_V2_TIMETABLES_URL,
      queryParameters: <String, dynamic>{"year": year, "semester": semester},
    );
    final data = response.data as Map<String, dynamic>;
    final summaries = List<TimetableListItem>.unmodifiable(
      (data["timetables"] as List<dynamic>).map(
        (summary) =>
            TimetableListItem.fromV2Json(summary as Map<String, dynamic>),
      ),
    );
    // Keep one slot per summary so timetable tabs can be rendered without
    // eagerly fanning out a detail request for every saved timetable.
    final timetables = summaries
        .map((summary) => Timetable(id: summary.id, lectures: const []))
        .toList(growable: false);

    return TimetableCollection(
      summaries: summaries,
      timetables: timetables,
      loadedTimetableIds: const <int>{},
    );
  }

  Future<Timetable> fetchMyTimetable(int year, int semester) async {
    _validateYear(year);
    _validateSemester(semester);

    final response = await _dio.get<Map<String, dynamic>>(
      API_V2_MY_TIMETABLE_URL,
      queryParameters: <String, dynamic>{"year": year, "semester": semester},
    );
    return Timetable.fromV2MyTimetable(
      response.data as Map<String, dynamic>,
      year: year,
      semester: semester,
    );
  }

  Future<int> create({
    required int year,
    required int semester,
    List<int> lectureIds = const <int>[],
    int? sourceTimetableId,
  }) async {
    _validateYear(year);
    _validateSemester(semester);
    _validateIds(lectureIds, "lectureIds");
    if (sourceTimetableId != null) {
      _validatePositiveId(sourceTimetableId, "sourceTimetableId");
      if (lectureIds.isNotEmpty) {
        throw ArgumentError(
          "lectureIds and sourceTimetableId cannot be used together",
        );
      }
    }

    final response = await _dio.post<Map<String, dynamic>>(
      API_V2_TIMETABLES_URL,
      data: <String, dynamic>{
        "year": year,
        "semester": semester,
        if (sourceTimetableId == null)
          "lectureIds": List<int>.of(lectureIds)
        else
          "sourceTimetableId": sourceTimetableId,
      },
    );
    final data = response.data as Map<String, dynamic>;
    final id = data["id"] as int;
    if (id <= 0) throw const FormatException("id must be positive");
    return id;
  }

  Future<Timetable> updateItems({
    required TimetableListItem summary,
    List<int> addedLectureIds = const <int>[],
    List<CustomBlock> addedCustomBlocks = const <CustomBlock>[],
    List<int> deletedLectureIds = const <int>[],
    List<int> deletedCustomBlockIds = const <int>[],
    List<CustomBlock> updatedCustomBlocks = const <CustomBlock>[],
  }) async {
    _validateIds(addedLectureIds, "addedLectureIds");
    _validateIds(deletedLectureIds, "deletedLectureIds");
    _validateIds(deletedCustomBlockIds, "deletedCustomBlockIds");
    for (var index = 0; index < addedCustomBlocks.length; index++) {
      if (!addedCustomBlocks[index].isValid) {
        throw ArgumentError.value(
          addedCustomBlocks[index],
          "addedCustomBlocks[$index]",
          "must be valid",
        );
      }
    }
    for (var index = 0; index < updatedCustomBlocks.length; index++) {
      final block = updatedCustomBlocks[index];
      if (!block.isValid || block.id <= 0) {
        throw ArgumentError.value(
          block,
          "updatedCustomBlocks[$index]",
          "must have a positive id and valid fields",
        );
      }
    }
    if (addedLectureIds.isEmpty &&
        addedCustomBlocks.isEmpty &&
        deletedLectureIds.isEmpty &&
        deletedCustomBlockIds.isEmpty &&
        updatedCustomBlocks.isEmpty) {
      throw ArgumentError("At least one timetable item edit is required");
    }

    final path = API_V2_TIMETABLE_ITEMS_URL.replaceFirst(
      "{id}",
      summary.id.toString(),
    );
    final response = await _dio.patch<Map<String, dynamic>>(
      path,
      data: <String, dynamic>{
        "adds": <String, dynamic>{
          "lectureIds": List<int>.of(addedLectureIds),
          "customBlocks": addedCustomBlocks
              .map((block) => block.toCreatePayload())
              .toList(),
        },
        "deletes": <String, dynamic>{
          "lectureIds": List<int>.of(deletedLectureIds),
          "customBlockIds": List<int>.of(deletedCustomBlockIds),
        },
        "updates": <String, dynamic>{
          "customBlocks": updatedCustomBlocks
              .map(
                (block) => <String, dynamic>{
                  "id": block.id,
                  ...block.toPayload(),
                },
              )
              .toList(),
        },
      },
    );
    return Timetable.fromV2Detail(
      response.data as Map<String, dynamic>,
      summary: summary,
    );
  }

  Future<void> delete(int id) async {
    _validatePositiveId(id, "id");
    await _dio.delete<Map<String, dynamic>>(
      API_V2_TIMETABLES_URL,
      data: <String, dynamic>{"id": id},
    );
  }

  Future<Timetable> fetchDetail(TimetableListItem summary) async {
    final response = await _dio.get<Map<String, dynamic>>(
      API_V2_TIMETABLE_ITEMS_URL.replaceFirst("{id}", summary.id.toString()),
    );
    return Timetable.fromV2Detail(
      response.data as Map<String, dynamic>,
      summary: summary,
    );
  }
}

void _validateYear(int year) {
  if (year <= 0) {
    throw ArgumentError.value(year, "year", "must be positive");
  }
}

void _validateSemester(int semester) {
  if (semester < 1 || semester > 4) {
    throw ArgumentError.value(semester, "semester", "must be between 1 and 4");
  }
}

void _validateIds(List<int> ids, String name) {
  for (var index = 0; index < ids.length; index++) {
    _validatePositiveId(ids[index], "$name[$index]");
  }
}

void _validatePositiveId(int id, String name) {
  if (id <= 0) {
    throw ArgumentError.value(id, name, "must be positive");
  }
}
