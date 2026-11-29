"""CUR-01B1: widen payroll denomination and add optional clinic preference."""
from alembic import op
import sqlalchemy as sa

revision = "cur0120261129"
down_revision = "n8261129n001"
branch_labels = None
depends_on = None

CODES = ('AED', 'AFN', 'ALL', 'AMD', 'AOA', 'ARS', 'AUD', 'AWG', 'AZN', 'BAM', 'BBD', 'BDT', 'BHD', 'BIF', 'BMD', 'BND', 'BOB', 'BRL', 'BSD', 'BTN', 'BWP', 'BYN', 'BZD', 'CAD', 'CDF', 'CHF', 'CLP', 'CNY', 'COP', 'CRC', 'CUP', 'CVE', 'CZK', 'DJF', 'DKK', 'DOP', 'DZD', 'EGP', 'ERN', 'ETB', 'EUR', 'FJD', 'FKP', 'GBP', 'GEL', 'GHS', 'GIP', 'GMD', 'GNF', 'GTQ', 'GYD', 'HKD', 'HNL', 'HTG', 'HUF', 'IDR', 'ILS', 'INR', 'IQD', 'IRR', 'ISK', 'JMD', 'JOD', 'JPY', 'KES', 'KGS', 'KHR', 'KMF', 'KPW', 'KRW', 'KWD', 'KYD', 'KZT', 'LAK', 'LBP', 'LKR', 'LRD', 'LSL', 'LYD', 'MAD', 'MDL', 'MGA', 'MKD', 'MMK', 'MNT', 'MOP', 'MRU', 'MUR', 'MVR', 'MWK', 'MXN', 'MYR', 'MZN', 'NAD', 'NGN', 'NIO', 'NOK', 'NPR', 'NZD', 'OMR', 'PAB', 'PEN', 'PGK', 'PHP', 'PKR', 'PLN', 'PYG', 'QAR', 'RON', 'RSD', 'RUB', 'RWF', 'SAR', 'SBD', 'SCR', 'SDG', 'SEK', 'SGD', 'SHP', 'SLE', 'SOS', 'SRD', 'SSP', 'STN', 'SVC', 'SYP', 'SZL', 'THB', 'TJS', 'TMT', 'TND', 'TOP', 'TRY', 'TTD', 'TWD', 'TZS', 'UAH', 'UGX', 'USD', 'UYU', 'UZS', 'VED', 'VES', 'VND', 'VUV', 'WST', 'XAF', 'XCD', 'XCG', 'XOF', 'XPF', 'YER', 'ZAR', 'ZMW', 'ZWG')
OLD = ('EUR', 'GBP', 'GHS', 'NGN', 'USD', 'XOF')
AMOUNTS = ("base_salary", "bonuses", "deductions", "net_pay")


def constraint(column, codes):
    return f"{column} IS NULL OR {column} IN (" + ",".join(repr(code) for code in codes) + ")"


def upgrade():
    with op.batch_alter_table("payroll_records") as batch:
        batch.drop_constraint("ck_payroll_currency_supported", type_="check")
        for col in AMOUNTS:
            batch.alter_column(col, existing_type=sa.Numeric(12, 2), type_=sa.Numeric(13, 3), existing_nullable=False)
        batch.create_check_constraint("ck_payroll_currency_supported", constraint("currency", CODES))
    with op.batch_alter_table("clinic_settings") as batch:
        batch.add_column(sa.Column("default_currency", sa.String(3), nullable=True))
        batch.create_check_constraint("ck_clinic_settings_default_currency", constraint("default_currency", CODES))


def downgrade():
    conn = op.get_bind()
    # Check every potential loss before issuing any DDL.
    checks = ["NOT ("+constraint("currency", OLD)+")"] + [f"{col} <> round({col}, 2)" for col in AMOUNTS]
    if conn.execute(sa.text("SELECT COUNT(*) FROM payroll_records WHERE " + " OR ".join(checks))).scalar_one():
        raise RuntimeError("Cannot downgrade: established currency or precision would be lost")
    if conn.execute(sa.text("SELECT COUNT(*) FROM clinic_settings WHERE default_currency IS NOT NULL")).scalar_one():
        raise RuntimeError("Cannot downgrade: established clinic currency preference would be lost")
    with op.batch_alter_table("clinic_settings") as batch:
        batch.drop_constraint("ck_clinic_settings_default_currency", type_="check")
        batch.drop_column("default_currency")
    with op.batch_alter_table("payroll_records") as batch:
        batch.drop_constraint("ck_payroll_currency_supported", type_="check")
        for col in AMOUNTS:
            batch.alter_column(col, existing_type=sa.Numeric(13, 3), type_=sa.Numeric(12, 2), existing_nullable=False)
        batch.create_check_constraint("ck_payroll_currency_supported", constraint("currency", OLD))
