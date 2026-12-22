"""PySpark port of dbt model gold/fact_study_v1 (one row per study), run on Snowflake via Snowpark Connect.

Reads the published SILVER tables, writes GOLD_STAGE.FACT_STUDY_SPARK. Never touches GOLD.FACT_STUDY_V1.

Usage: python fact_study_v1.py [--database CTG_PROD] [--source-schema SILVER] [--target GOLD_STAGE.FACT_STUDY_SPARK]
"""
import argparse
import json

from snowflake import snowpark_connect  # must precede pyspark: SCOS ships its own pyspark client
from snowflake.snowpark import Session
from pyspark.sql import Column, DataFrame, SparkSession
from pyspark.sql import functions as F

# Snowflake HASH() (64-bit) has no Spark equivalent - Spark hash() is 32-bit Murmur3 and SCOS 1.51 cannot call
# Snowflake UDFs. This view keeps lead_sponsor_key bit-identical to the dbt sponsor_key macro, so joins to
# DIM_SPONSOR / BRIDGE_STUDY_SPONSOR keep working.
SPONSOR_KEY_VIEW_DDL = """
create or replace view {db}.GOLD_STAGE.SPARK_SPONSOR_KEY_LOOKUP
  comment = 'Sponsor name -> dbt sponsor_key (HASH). Lookup for the PySpark fact_study port.'
as select distinct name, HASH('sponsor', REGEXP_REPLACE(LOWER(TRIM(name)), '\\\\s+', ' ')) as sponsor_key
from {db}.{src}.SPONSORS where name is not null
-- dbt hashes a missing lead sponsor too: HASH('sponsor', NULL) is a real key, not NULL. Joined null-safe.
union all select null, HASH('sponsor', REGEXP_REPLACE(LOWER(TRIM(null::varchar)), '\\\\s+', ' '))
"""


# ---------------------------------------------------------------- macros (macros/helpers.sql)
def status_group(c: Column) -> Column:
    return (F.when(c.isin("RECRUITING", "NOT_YET_RECRUITING", "ENROLLING_BY_INVITATION", "ACTIVE_NOT_RECRUITING"), "Active")
             .when(c == "COMPLETED", "Completed")
             .when(c.isin("TERMINATED", "WITHDRAWN", "SUSPENDED"), "Stopped")
             .when(c.isin("AVAILABLE", "NO_LONGER_AVAILABLE", "TEMPORARILY_NOT_AVAILABLE", "APPROVED_FOR_MARKETING", "WITHHELD"), "Expanded access")
             .otherwise("Unknown"))


def phase_group(c: Column) -> Column:
    return (F.when(c.isNull(), "Not applicable (observational)")
             .when(c == "NA", "Not applicable (device/behavioral)")
             .when(c.isin("EARLY_PHASE1", "PHASE1", "PHASE1/PHASE2"), "Early (Ph 0-1/2)")
             .when(c.isin("PHASE2", "PHASE2/PHASE3"), "Mid (Ph 2-2/3)")
             .when(c == "PHASE3", "Late (Ph 3)")
             .when(c == "PHASE4", "Post-market (Ph 4)")
             .otherwise("Other"))


def age_years(num: Column, unit: Column) -> Column:
    n = num.cast("double")
    return (F.when(unit.like("year%"), n)
             .when(unit.like("month%"), n / 12)
             .when(unit.like("week%"), n / 52.1775)
             .when(unit.like("day%"), n / 365.25)
             .when(unit.like("hour%"), n / 8766)
             .when(unit.like("minute%"), n / 525960))  # no match -> NULL, as in the SQL CASE


def listagg_distinct_sorted(c: Column, sep: str) -> Column:
    """listagg(distinct c, sep) within group (order by c)."""
    return F.array_join(F.array_sort(F.collect_set(c)), sep)


# ---------------------------------------------------------------- model
def build(spark: SparkSession, db: str, src: str) -> DataFrame:
    t = lambda name: spark.read.table(f"{db}.{src}.{name}")
    s, d, e, cv = t("STUDIES"), t("DESIGNS"), t("ELIGIBILITIES"), t("CALCULATED_VALUES")
    sponsors, countries, interventions, conditions = t("SPONSORS"), t("COUNTRIES"), t("INTERVENTIONS"), t("CONDITIONS")
    sponsor_keys = spark.read.table(f"{db}.GOLD_STAGE.SPARK_SPONSOR_KEY_LOOKUP")

    lead_sp = (sponsors.where(F.col("lead_or_collaborator") == "lead").groupBy("nct_id")
               .agg(F.any_value("name").alias("lead_name"), F.any_value("agency_class").alias("lead_class")))
    collab = (sponsors.where(F.col("lead_or_collaborator") == "collaborator").groupBy("nct_id")
              .agg(F.count(F.lit(1)).alias("n_collab")))
    ctry = (countries.where(~F.col("removed")).groupBy("nct_id")
            .agg(F.countDistinct("name").alias("n_countries"), listagg_distinct_sorted(F.col("name"), "; ").alias("countries")))
    itypes = interventions.groupBy("nct_id").agg(listagg_distinct_sorted(F.col("intervention_type"), "|").alias("itypes"))
    # listagg(name, '; ') within group (order by id): sort (id, name) structs, then project name
    conds = (conditions.groupBy("nct_id")
             .agg(F.array_join(F.transform(F.array_sort(F.collect_list(F.struct("id", "name"))), lambda x: x["name"]), "; ")
                  .alias("cond_names"), F.count(F.lit(1)).alias("n_conds")))

    j = s.alias("s")
    for df, a in [(d, "d"), (e, "e"), (cv, "cv"), (lead_sp, "lead_sp"), (collab, "collab"), (ctry, "ctry"), (itypes, "itypes"), (conds, "conds")]:
        j = j.join(df.alias(a), F.col(f"{a}.nct_id") == F.col("s.nct_id"), "left")
    # null-safe: a study with no lead sponsor gets the HASH('sponsor', NULL) row, as in dbt
    j = j.join(sponsor_keys.alias("sk"), F.col("sk.name").eqNullSafe(F.col("lead_sp.lead_name")), "left")

    c = F.col
    # explicit casts pin the dbt contract types (_gold.yml), not just the values
    return j.select(
        c("s.nct_id"), c("s.brief_title"), c("s.official_title"), c("s.acronym"), c("s.study_type"), c("s.overall_status"),
        status_group(c("s.overall_status")).alias("status_group"),
        c("s.phase"), phase_group(c("s.phase")).alias("phase_group"),
        c("d.primary_purpose"), c("d.allocation"), c("d.intervention_model"), c("d.masking"),
        c("s.enrollment"), c("s.enrollment_type"), c("s.start_date"), F.year("s.start_date").cast("decimal(4,0)").alias("start_year"),
        c("s.primary_completion_date"), c("s.completion_date"), c("s.study_first_posted_date"),
        c("s.results_first_posted_date"), c("s.last_update_posted_date"), c("s.has_results"),
        c("cv.months_to_report_results"), c("cv.actual_duration").alias("duration_months"),
        c("sk.sponsor_key").alias("lead_sponsor_key"),
        c("lead_sp.lead_name").alias("lead_sponsor_name"), c("lead_sp.lead_class").alias("lead_sponsor_class"),
        F.coalesce(c("collab.n_collab"), F.lit(0)).cast("decimal(18,0)").alias("number_of_collaborators"),
        F.coalesce(c("cv.number_of_facilities"), F.lit(0)).alias("number_of_sites"),
        F.coalesce(c("ctry.n_countries"), F.lit(0)).cast("decimal(18,0)").alias("number_of_countries"),
        c("ctry.countries"), c("cv.has_us_facility").alias("has_us_site"),
        c("s.is_fda_regulated_drug"), c("s.is_fda_regulated_device"), c("s.is_unapproved_device"), c("s.has_dmc"),
        c("e.gender"), c("e.healthy_volunteers"),
        age_years(c("cv.minimum_age_num"), c("cv.minimum_age_unit")).alias("minimum_age_years"),
        age_years(c("cv.maximum_age_num"), c("cv.maximum_age_unit")).alias("maximum_age_years"),
        c("itypes.itypes").alias("intervention_types"),
        F.coalesce(c("conds.n_conds"), F.lit(0)).cast("decimal(18,0)").alias("number_of_conditions"),
        c("conds.cond_names").alias("conditions"),
        F.concat(F.lit("https://clinicaltrials.gov/study/"), c("s.nct_id")).alias("study_url"),
        c("s.version_hash"), c("s.source_loaded_at"),
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--connection", default="spark-connect")
    ap.add_argument("--database", default="CTG_PROD")
    ap.add_argument("--source-schema", default="SILVER")
    ap.add_argument("--target", default="GOLD_STAGE.FACT_STUDY_SPARK")
    ap.add_argument("--run-id", default="manual")
    a = ap.parse_args()
    if a.target.upper().split(".")[-1] == "FACT_STUDY_V1":
        raise SystemExit("refusing to write over the dbt-owned FACT_STUDY_V1")

    sp = Session.builder.configs({"connection_name": a.connection, "database": a.database, "schema": "GOLD_STAGE"}).create()
    sp.query_tag = json.dumps({"app": "ctg", "layer": "transform", "engine": "spark", "model": "fact_study_v1", "run_id": a.run_id})
    sp.sql(SPONSOR_KEY_VIEW_DDL.format(db=a.database, src=a.source_schema)).collect()
    spark = snowpark_connect.server.init_spark_session()

    build(spark, a.database, a.source_schema).write.mode("overwrite").saveAsTable(f"{a.database}.{a.target}")
    print("rows written:", spark.read.table(f"{a.database}.{a.target}").count())


if __name__ == "__main__":
    main()
