use std::collections::BTreeMap;

use serde_json::{Value, json};

use crate::ml_data::{self, MlData};
use crate::ml_db::{CLIP_ML_VERSION, FACE_ML_VERSION};
use crate::ml_store::{self, MlStore};

const FACE: &str = "face";
const CLIP: &str = "clip";

pub struct Indexed {
    pub file_id: i64,
    pub width: i64,
    pub height: i64,
    pub faces: Option<Vec<IndexedFace>>,
    pub clip: Option<Vec<f32>>,
}

pub struct IndexedFace {
    pub face_id: String,
    pub box_xyxy: [f32; 4],
    pub landmarks: Vec<[f32; 2]>,
    pub score: f32,
    pub blur: f32,
    pub embedding: Vec<f32>,
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("the ML result has a number that is not finite")]
    NotFinite,
    #[error("the {0} part of the ML data would not be read back")]
    Unreadable(&'static str),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Data(#[from] ml_data::Error),
    #[error(transparent)]
    Store(#[from] ml_store::Error),
}

pub type Result<T> = std::result::Result<T, Error>;
pub fn store_locally(store: &MlStore, indexed: &Indexed) -> Result<()> {
    let parts: BTreeMap<&str, Value> = indexed.parts()?.into_iter().collect();
    let data = indexed.read_back(&serde_json::to_vec(&parts)?)?;
    store.put_ml_data(&[data])?;
    Ok(())
}

impl Indexed {
    fn parts(&self) -> Result<Vec<(&'static str, Value)>> {
        let mut parts = Vec::new();
        if let Some(faces) = &self.faces {
            parts.push((FACE, self.face_part(faces)?));
        }
        if let Some(clip) = &self.clip {
            parts.push((
                CLIP,
                json!({"embedding": numbers(clip)?, "version": CLIP_ML_VERSION}),
            ));
        }
        Ok(parts)
    }

    fn face_part(&self, faces: &[IndexedFace]) -> Result<Value> {
        let faces = if faces.is_empty() {
            vec![self.no_face()]
        } else {
            faces.iter().map(IndexedFace::json).collect::<Result<_>>()?
        };
        Ok(json!({
            "faces": faces,
            "version": FACE_ML_VERSION,
            "height": self.height,
            "width": self.width,
        }))
    }

    fn no_face(&self) -> Value {
        json!({
            "faceID": format!("{}_0_0_0_0", self.file_id),
            "embedding": [],
            "detection": {
                "box": {"x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0},
                "landmarks": [],
            },
            "score": 0.0,
            "blur": 0.0,
        })
    }

    fn read_back(&self, json: &[u8]) -> Result<MlData> {
        let data = MlData::from_json(self.file_id, json)?;
        Ok(MlData {
            file_id: self.file_id,
            faces: self
                .faces
                .as_ref()
                .map(|_| data.faces.ok_or(Error::Unreadable(FACE)))
                .transpose()?,
            clip: self
                .clip
                .as_ref()
                .map(|_| data.clip.ok_or(Error::Unreadable(CLIP)))
                .transpose()?,
        })
    }
}

impl IndexedFace {
    fn json(&self) -> Result<Value> {
        let [x_min, y_min, x_max, y_max] = self.box_xyxy.map(unit);
        let landmarks: Vec<Value> = self
            .landmarks
            .iter()
            .map(|[x, y]| json!({"x": unit(*x), "y": unit(*y)}))
            .collect();
        Ok(json!({
            "faceID": self.face_id,
            "embedding": numbers(&self.embedding)?,
            "detection": {
                "box": {"x": x_min, "y": y_min, "width": x_max - x_min, "height": y_max - y_min},
                "landmarks": landmarks,
            },
            "score": number(self.score)?,
            "blur": number(self.blur)?,
        }))
    }
}

fn unit(value: f32) -> f64 {
    if value.is_nan() || value > 1.0 {
        1.0
    } else if value > 0.0 {
        f64::from(value)
    } else {
        0.0
    }
}

fn number(value: f32) -> Result<f64> {
    if value.is_finite() {
        Ok(f64::from(value))
    } else {
        Err(Error::NotFinite)
    }
}

fn numbers(values: &[f32]) -> Result<Vec<f64>> {
    values.iter().copied().map(number).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ml_db::CLIP_EMBEDDING_DIMENSIONS;

    #[test]
    fn local_result_stores_the_image_size_and_clip_even_without_faces() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        let indexed = Indexed {
            file_id: 7,
            width: 4032,
            height: 3024,
            faces: Some(Vec::new()),
            clip: Some(vec![0.25; CLIP_EMBEDDING_DIMENSIONS]),
        };
        store_locally(&store, &indexed).unwrap();

        let faces = store
            .db()
            .get_faces_for_file_ids(&[7], FACE_ML_VERSION)
            .unwrap();
        let [no_face] = faces.as_slice() else {
            panic!("expected one face row, got {}", faces.len());
        };
        assert_eq!(no_face.face_id, "7_0_0_0_0");
        assert!(no_face.embedding.is_empty());
        assert_eq!((no_face.image_width, no_face.image_height), (4032, 3024));
        let clips = store
            .db()
            .get_clip_embeddings_for_file_ids(&[7], CLIP_ML_VERSION)
            .unwrap();
        assert_eq!(clips.len(), 1);
        assert_eq!(clips[0].embedding, vec![0.25; CLIP_EMBEDDING_DIMENSIONS]);
    }
}
