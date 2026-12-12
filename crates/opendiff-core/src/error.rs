use thiserror::Error;

pub type Result<T> = std::result::Result<T, OpenDiffError>;

#[derive(Debug, Error)]
pub enum OpenDiffError {
    #[error("database error: {0}")]
    Database(#[from] rusqlite::Error),

    #[error("i/o error: {0}")]
    Io(#[from] std::io::Error),

    #[error("csv error: {0}")]
    Csv(#[from] csv::Error),

    #[error("json serialization error: {0}")]
    Json(#[from] serde_json::Error),

    #[error("csv import error at row {row}: {message}")]
    CsvImport { row: usize, message: String },

    #[error("invalid date '{value}': expected YYYY-MM-DD format")]
    InvalidDate { value: String },

    #[error("negative {field} is not allowed: {value}")]
    NegativeValue { field: &'static str, value: i64 },

    #[error("invalid field '{field}': {message}")]
    Validation {
        field: &'static str,
        message: String,
    },

    #[error("{entity} with id {id} not found")]
    NotFound { entity: &'static str, id: i64 },

    #[error("unsupported database schema version {version} (max supported: {max_supported})")]
    UnsupportedSchemaVersion { version: u32, max_supported: u32 },
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn error_display_messages_are_descriptive() {
        let date_err = OpenDiffError::InvalidDate {
            value: "2025/01/01".to_owned(),
        };
        assert_eq!(
            date_err.to_string(),
            "invalid date '2025/01/01': expected YYYY-MM-DD format"
        );

        let neg_err = OpenDiffError::NegativeValue {
            field: "cost_cents",
            value: -150,
        };
        assert_eq!(
            neg_err.to_string(),
            "negative cost_cents is not allowed: -150"
        );

        let not_found = OpenDiffError::NotFound {
            entity: "Vehicle",
            id: 42,
        };
        assert_eq!(not_found.to_string(), "Vehicle with id 42 not found");

        let csv_err = OpenDiffError::CsvImport {
            row: 3,
            message: "missing odometer".to_owned(),
        };
        assert_eq!(
            csv_err.to_string(),
            "csv import error at row 3: missing odometer"
        );
    }

    #[test]
    fn converts_from_rusqlite_error() {
        let sqlite_err = rusqlite::Error::QueryReturnedNoRows;
        let err: OpenDiffError = sqlite_err.into();
        assert!(matches!(err, OpenDiffError::Database(_)));
    }
}
