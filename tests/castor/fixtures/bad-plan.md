# Plan: shared notes list

Add a notes list to a small web app. Users create a note and read the list back.

## File-tree diff

```
src/
  notes/
    note_repository.py     # new: reads and writes note rows
    note_service.py        # new: creates a note, lists notes
    note_routes.py         # new: POST /notes, GET /notes
    note_formatter.py      # new: formats a note for display
  utils/
    note_helpers.py        # new: misc note helpers
tests/
  notes/
    test_note_repository.py
```

## Call-stack trees

```
POST /notes  (note_routes.create_note)
  note_service.create_note(title, body)
    note_repository.insert_note(title, body)
    !raise EmptyTitleError -> 422
```

## Contracts

```
note_repository.insert_note(title: str, body: str) -> Note
note_repository.list_notes() -> list[Note]
note_service.create_note(title: str, body: str) -> Note
```

## Slice 1: repository layer (about 90 lines of production code)

- Add `note_repository.py` with `insert_note` and `list_notes`, plus its tests.
- `note_repository.list_notes` is a TODO stub for now: it returns an empty list.

## Slice 2: service, routes and formatting (about 150 lines of production code)

- Add `note_service.py`, `note_routes.py` and `note_formatter.py`.
- Try-it: run the app, then `curl -X POST localhost:8000/notes -d '{"title":"a","body":"b"}'`. Expect a 201 and the new note in `GET /notes`.
