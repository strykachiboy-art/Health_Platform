"""Explicit opt-in selection windows for already-authorized record lists.

No clinic or actor input; callers must establish their normal scope before
applying this window. Never use selection results as mutation authorization.
"""
from dataclasses import dataclass
from app.core.exceptions import ValidationError

MAX_ID = 2147483647


def positive_int(raw, name, maximum=MAX_ID):
    if isinstance(raw, str):
        if not raw.isascii() or not raw.isdecimal() or len(raw) > 10:
            raise ValidationError(f"Invalid {name}")
        raw = int(raw)
    if type(raw) is not int or not 1 <= raw <= maximum:
        raise ValidationError(f"Invalid {name}")
    return raw


def exact_id_arg(args):
    if 'exact_id' not in args:
        return {}
    if len(args.getlist('exact_id')) != 1:
        raise ValidationError('Invalid exact_id')
    return {'exact_id': positive_int(args.get('exact_id'), 'exact_id')}


@dataclass(frozen=True)
class SelectionWindow:
    page: int = 1
    per_page: int = 30
    exact_id: int | None = None
    status: str | None = None

    def __post_init__(self):
        if type(self.page) is not int or type(self.per_page) is not int or (self.exact_id is not None and type(self.exact_id) is not int):
            raise ValidationError("Invalid selection window")
        if self.status is not None and (type(self.status) is not str or not self.status or len(self.status) > 32):
            raise ValidationError("Invalid selection status")
        positive_int(self.page, 'page', 10000)
        positive_int(self.per_page, 'per_page', 50)
        if self.exact_id is not None:
            positive_int(self.exact_id, 'exact_id')

    @classmethod
    def parse(cls, args):
        keys = {'selection_page', 'selection_limit', 'exact_id', 'selection_status'}
        if not keys.intersection(args):
            return None
        if any(len(args.getlist(key)) != 1 for key in keys.intersection(args)):
            raise ValidationError('Duplicate selection parameters')
        return cls(
            positive_int(args.get('selection_page', '1'), 'selection_page', 10000),
            positive_int(args.get('selection_limit', '30'), 'selection_limit', 50),
            exact_id_arg(args).get('exact_id'),
            args.get('selection_status'),
        )

    def apply(self, statement, model, status_type, *, string_status=False):
        if self.status is not None:
            try:
                status = status_type(self.status)
            except (ValueError, TypeError) as exc:
                raise ValidationError("Invalid selection status") from exc
            statement = statement.where(model.status == (status.value if string_status else status))
        if self.exact_id is not None:
            statement = statement.where(model.id == self.exact_id)
        return statement.offset((self.page - 1) * self.per_page).limit(self.per_page + 1)

    def split(self, rows):
        return rows[:self.per_page], {
            'page': self.page, 'per_page': self.per_page,
            'has_next': len(rows) > self.per_page,
        }
