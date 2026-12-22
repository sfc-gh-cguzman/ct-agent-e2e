{#- Protocol / SAP / ICF PDFs posted to CT.gov (documentSection). Not in AACT's core set;
    useful for document-AI enrichment. -#}
select
    {{ sid("s.nct_id", "'large_doc'", "f.index") }} as id,
    s.nct_id,
    f.value:typeAbbrev::varchar as type_abbrev,
    f.value:label::varchar as label,
    f.value:filename::varchar as filename,
    {{ ctg_date('f.value:date') }} as document_date,
    {{ ctg_date('f.value:uploadDate') }} as upload_date,
    f.value:size::number as size_bytes,
    f.value:hasProtocol::boolean as has_protocol,
    f.value:hasSap::boolean as has_sap,
    f.value:hasIcf::boolean as has_icf,
    'https://cdn.clinicaltrials.gov/large-docs/' || right(s.nct_id, 2) || '/' || s.nct_id || '/'
        || f.value:filename::varchar as url
from {{ ref('stg_study') }} s,
     lateral flatten(input => s.p:documentSection:largeDocumentModule:largeDocs) f
