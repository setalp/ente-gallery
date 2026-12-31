use std::collections::{HashMap, HashSet};

use ente_photos::discover;
pub use ente_photos::discover::DiscoverQuery;
use ente_photos::ml_commit;
use ente_photos::ml_data::MlData;
use ente_photos::ml_db;
pub use ente_photos::ml_db::{ClipEmbedding, FaceRow, FaceWithoutEmbedding};
use ente_photos::ml_store;
pub use ente_photos::ml_store::{
    ClipQuery, ClipSimilarity, FaceDistance, FillOutcome, FillState, Index, MeanSuggestion,
    MedianQuery, MedianSuggestion, PersonFaces, RegroupPolicy, RegroupReason,
};
use flutter_rust_bridge::frb;

use super::ml_indexing_api::MlAnalysis;
use super::vecdb_api::{
    VecDbKeyMatches, VecDbMatch, VecDbStats, to_api_key_matches, to_api_matches, to_api_stats,
};

#[frb]
pub enum MlDbError {
    Downgrade { message: String },
    Index { message: String },
    StaleClusteringRun { message: String },
    Other { message: String },
}

impl From<ml_db::Error> for MlDbError {
    fn from(error: ml_db::Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            ml_db::Error::Downgrade { .. } => Self::Downgrade { message },
            _ => Self::Other { message },
        }
    }
}

impl From<ml_store::Error> for MlDbError {
    fn from(error: ml_store::Error) -> Self {
        match error {
            ml_store::Error::Database(error) => Self::from(error),
            ml_store::Error::Index(_) => Self::Index {
                message: ente_core::error::chain(&error),
            },
            ml_store::Error::StaleClusteringRun => Self::StaleClusteringRun {
                message: ente_core::error::chain(&error),
            },
            other => Self::Other {
                message: ente_core::error::chain(&other),
            },
        }
    }
}

impl From<ml_commit::Error> for MlDbError {
    fn from(error: ml_commit::Error) -> Self {
        match error {
            ml_commit::Error::Store(error) => Self::from(error),
            other => Self::Other {
                message: ente_core::error::chain(&other),
            },
        }
    }
}

#[frb(mirror(FaceRow))]
pub struct _FaceRow {
    pub file_id: i64,
    pub face_id: String,
    pub detection_json: String,
    pub embedding: Vec<f64>,
    pub score: f64,
    pub blur: f64,
    pub is_sideways: bool,
    pub image_height: i64,
    pub image_width: i64,
    pub ml_version: i64,
}

#[frb(mirror(FaceWithoutEmbedding))]
pub struct _FaceWithoutEmbedding {
    pub face_id: String,
    pub file_id: i64,
    pub score: f64,
    pub detection_json: String,
    pub blur: f64,
    pub image_height: i64,
    pub image_width: i64,
}

#[frb(mirror(ClipEmbedding))]
pub struct _ClipEmbedding {
    pub file_id: i64,
    pub embedding: Vec<f64>,
    pub version: i64,
}

#[frb(mirror(MeanSuggestion))]
pub struct _MeanSuggestion {
    pub cluster_id: String,
    pub distance: f64,
    pub person_cluster_id: String,
}

#[frb(mirror(MedianQuery))]
pub struct _MedianQuery {
    pub person_cluster_ids: Vec<String>,
    pub candidate_cluster_ids: Vec<String>,
}

#[frb(mirror(MedianSuggestion))]
pub struct _MedianSuggestion {
    pub cluster_id: String,
    pub distance: f64,
}

#[frb(mirror(PersonFaces))]
pub struct _PersonFaces {
    pub person_id: String,
    pub face_ids: Vec<String>,
}

#[frb(mirror(ClipQuery))]
pub struct _ClipQuery {
    pub embedding: Vec<f32>,
    pub minimum_similarity: f64,
}

#[frb(mirror(ClipSimilarity))]
pub struct _ClipSimilarity {
    pub file_id: i64,
    pub similarity: f64,
}

#[frb(mirror(DiscoverQuery))]
pub struct _DiscoverQuery {
    pub query: String,
    pub minimum_similarity: f64,
}

#[frb(mirror(FaceDistance))]
pub struct _FaceDistance {
    pub face_id: String,
    pub distance: f64,
}

#[frb(mirror(Index))]
pub enum _Index {
    Clip,
    ClusterCentroid,
    Face,
}

#[frb(mirror(FillState))]
pub enum _FillState {
    Filled,
    Filling,
    Stale,
}

#[frb(mirror(RegroupPolicy))]
pub enum _RegroupPolicy {
    Never,
    WhenDue,
    Now,
}

#[frb(mirror(RegroupReason))]
pub enum _RegroupReason {
    FirstRun,
    Requested,
    BacklogDone,
    Growth,
    Age,
}

#[frb(mirror(FillOutcome))]
pub enum _FillOutcome {
    Completed,
    AlreadyFilled,
    Superseded,
}

pub struct FillReport {
    pub outcome: FillOutcome,
    pub rows: u32,
    pub indexed: u32,
    pub skipped: u32,
    pub resumed: bool,
}

impl From<ml_store::FillReport> for FillReport {
    fn from(report: ml_store::FillReport) -> Self {
        Self {
            outcome: report.outcome,
            rows: report.rows as u32,
            indexed: report.indexed as u32,
            skipped: report.skipped as u32,
            resumed: report.resumed,
        }
    }
}

pub enum GraphClustering {
    Deferred,
    UpToDate,
    Updated {
        new_faces: u32,
        joined_existing: u32,
        new_groups: u32,
        lone_faces: u32,
        person_joins: u32,
        person_join_faces: u32,
        joined_clusters: Vec<String>,
        elapsed_ms: u32,
    },
    Regrouped {
        reason: RegroupReason,
        faces: u32,
        groups: u32,
        lone_faces: u32,
        kept_ids: u32,
        moved_faces: u32,
        person_joins: u32,
        person_join_faces: u32,
        joined_clusters: Vec<String>,
        graph_build_ms: u32,
        elapsed_ms: u32,
    },
}

impl From<ml_store::GraphClustering> for GraphClustering {
    fn from(clustering: ml_store::GraphClustering) -> Self {
        match clustering {
            ml_store::GraphClustering::Deferred => Self::Deferred,
            ml_store::GraphClustering::UpToDate => Self::UpToDate,
            ml_store::GraphClustering::Updated(update) => Self::Updated {
                new_faces: update.new_faces as u32,
                joined_existing: update.joined_existing as u32,
                new_groups: update.new_groups as u32,
                lone_faces: update.lone_faces as u32,
                person_joins: update.person_joins as u32,
                joined_clusters: update.joined_clusters,
                person_join_faces: update.person_join_faces as u32,
                elapsed_ms: update.elapsed.as_millis() as u32,
            },
            ml_store::GraphClustering::Regrouped(regroup) => Self::Regrouped {
                reason: regroup.reason,
                faces: regroup.faces as u32,
                groups: regroup.groups as u32,
                lone_faces: regroup.lone_faces as u32,
                kept_ids: regroup.kept_ids as u32,
                moved_faces: regroup.moved_faces as u32,
                person_joins: regroup.person_joins as u32,
                joined_clusters: regroup.joined_clusters,
                person_join_faces: regroup.person_join_faces as u32,
                graph_build_ms: regroup.graph_build.as_millis() as u32,
                elapsed_ms: regroup.elapsed.as_millis() as u32,
            },
        }
    }
}

fn search_params(
    limit: Option<u32>,
    max_distance: Option<f32>,
    exact: bool,
    allowed_keys: Option<Vec<String>>,
) -> ml_store::SearchParams {
    ml_store::SearchParams {
        limit: limit.map(|value| value as usize),
        max_distance,
        exact,
        allowed_keys,
    }
}

#[frb(opaque)]
pub struct MlStore {
    pub(crate) inner: ml_store::MlStore,
}

impl MlStore {
    pub fn open(path: String) -> Result<MlStore, MlDbError> {
        Ok(Self {
            inner: ml_store::MlStore::open(path)?,
        })
    }

    pub fn release(&self) -> Result<(), MlDbError> {
        Ok(self.inner.release()?)
    }

    pub fn fill_state(&self, index: Index) -> Result<FillState, MlDbError> {
        Ok(self.inner.fill_state(index)?)
    }

    pub fn fill_clip_index(&self, force: bool) -> Result<FillReport, MlDbError> {
        Ok(self.inner.fill_clip_index(force)?.into())
    }

    pub fn fill_cluster_centroid_index(&self, force: bool) -> Result<FillReport, MlDbError> {
        Ok(self.inner.fill_cluster_centroid_index(force)?.into())
    }

    pub fn store_analysis(&self, analysis: &MlAnalysis) -> Result<(), MlDbError> {
        ml_commit::store_locally(&self.inner, &analysis.indexed)?;
        Ok(())
    }

    pub fn put_ml_data(
        &self,
        file_id: i64,
        faces: Option<Vec<FaceRow>>,
        clip: Option<ClipEmbedding>,
    ) -> Result<(), MlDbError> {
        Ok(self.inner.put_ml_data(&[MlData {
            file_id,
            faces,
            clip,
        }])?)
    }

    pub fn delete_clip(&self, file_ids: Vec<i64>) -> Result<(), MlDbError> {
        Ok(self.inner.delete_clip(&file_ids)?)
    }

    pub fn delete_all_clip(&self) -> Result<(), MlDbError> {
        Ok(self.inner.delete_all_clip()?)
    }

    pub fn delete_cluster_summary(&self, cluster_id: String) -> Result<(), MlDbError> {
        Ok(self.inner.delete_cluster_summary(&cluster_id)?)
    }

    pub fn drop_clusters_and_person_table(&self, faces: bool) -> Result<(), MlDbError> {
        Ok(self.inner.drop_clusters_and_person_table(faces)?)
    }

    pub fn cluster_faces_by_graph(
        &self,
        file_ids: Vec<i64>,
        regroup: RegroupPolicy,
        caught_up: Option<bool>,
        expected_epoch: Option<u64>,
        rejected_faces: HashMap<String, Vec<String>>,
    ) -> Result<GraphClustering, MlDbError> {
        let request = ml_store::GraphClusteringRequest {
            file_ids: file_ids.into_iter().collect(),
            regroup,
            caught_up,
            expected_epoch,
            rejected_faces,
        };
        Ok(self.inner.cluster_faces_by_graph(&request)?.into())
    }

    pub fn cluster_mutation_epoch(&self) -> Result<u64, MlDbError> {
        Ok(self.inner.current_cluster_mutation_epoch())
    }

    pub fn recluster_faces(
        &self,
        face_ids: Vec<String>,
        file_creation_times: HashMap<i64, i64>,
        distance_threshold: f64,
    ) -> Result<HashMap<String, String>, MlDbError> {
        Ok(self
            .inner
            .recluster_faces(&face_ids, &file_creation_times, distance_threshold)?)
    }

    pub fn refresh_cluster_averages(
        &self,
        cluster_face_counts: HashMap<String, i64>,
        ignored_cluster_ids: Vec<String>,
        min_cluster_size: i64,
    ) -> Result<HashSet<String>, MlDbError> {
        let ignored_cluster_ids = ignored_cluster_ids.into_iter().collect();
        Ok(self.inner.refresh_cluster_averages(
            &cluster_face_counts,
            &ignored_cluster_ids,
            min_cluster_size,
        )?)
    }

    pub fn search_cluster_centroids(
        &self,
        cluster_ids: Vec<String>,
        allowed_cluster_ids: Vec<String>,
        limit: u32,
        max_distance: f32,
    ) -> Result<Vec<Vec<VecDbMatch>>, MlDbError> {
        Ok(self
            .inner
            .search_cluster_centroids(
                &cluster_ids,
                allowed_cluster_ids,
                limit as usize,
                max_distance,
            )?
            .into_iter()
            .map(to_api_matches)
            .collect())
    }

    pub fn suggest_clusters_by_mean(
        &self,
        person_cluster_ids: Vec<String>,
        candidate_cluster_ids: Vec<String>,
        max_distance: f64,
        ignored_by_person_cluster: HashMap<String, Vec<String>>,
    ) -> Result<Vec<MeanSuggestion>, MlDbError> {
        let ignored_by_person_cluster = ignored_by_person_cluster
            .into_iter()
            .map(|(person_cluster_id, cluster_ids)| {
                (person_cluster_id, cluster_ids.into_iter().collect())
            })
            .collect();
        Ok(self.inner.suggest_clusters_by_mean(
            &person_cluster_ids,
            &candidate_cluster_ids,
            max_distance,
            &ignored_by_person_cluster,
        )?)
    }

    pub fn suggest_clusters_by_median(
        &self,
        queries: Vec<MedianQuery>,
        sample_size: u32,
        max_distance: f64,
        good_distance: f64,
    ) -> Result<Vec<Vec<MedianSuggestion>>, MlDbError> {
        Ok(self.inner.suggest_clusters_by_median(
            &queries,
            sample_size as usize,
            max_distance,
            good_distance,
        )?)
    }

    pub fn distances_to_person_averages(
        &self,
        requests: Vec<PersonFaces>,
    ) -> Result<Vec<Option<Vec<FaceDistance>>>, MlDbError> {
        Ok(self.inner.distances_to_person_averages(&requests)?)
    }

    pub fn max_similarities_to_persons(
        &self,
        cluster_id: String,
        person_ids: Vec<String>,
    ) -> Result<HashMap<String, f64>, MlDbError> {
        Ok(self
            .inner
            .max_similarities_to_persons(&cluster_id, &person_ids.into_iter().collect())?)
    }

    pub fn scan_clip_similarities(
        &self,
        queries: Vec<ClipQuery>,
    ) -> Result<Vec<Vec<ClipSimilarity>>, MlDbError> {
        Ok(self.inner.scan_clip_similarities(&queries)?)
    }

    pub fn discover_matches(
        &self,
        queries: Vec<DiscoverQuery>,
    ) -> Result<Vec<Vec<i64>>, MlDbError> {
        Ok(discover::matches(&self.inner, &queries)?)
    }

    pub fn clear_all(&self) -> Result<(), MlDbError> {
        Ok(self.inner.clear_all()?)
    }

    pub fn search(
        &self,
        index: Index,
        query: Vec<f32>,
        limit: Option<u32>,
        max_distance: Option<f32>,
        exact: bool,
        allowed_keys: Option<Vec<String>>,
    ) -> Result<Vec<VecDbMatch>, MlDbError> {
        let params = search_params(limit, max_distance, exact, allowed_keys);
        Ok(to_api_matches(self.inner.search(index, &query, &params)?))
    }

    pub fn bulk_search_stored(
        &self,
        index: Index,
        keys: Vec<String>,
        count: u32,
        max_distance: Option<f32>,
        exact: bool,
        restrict_to_input: bool,
    ) -> Result<Vec<VecDbKeyMatches>, MlDbError> {
        Ok(self
            .inner
            .bulk_search_stored(
                index,
                &keys,
                count as usize,
                max_distance,
                exact,
                restrict_to_input,
            )?
            .into_iter()
            .map(to_api_key_matches)
            .collect())
    }

    pub fn stats(&self, index: Index) -> Result<VecDbStats, MlDbError> {
        Ok(to_api_stats(self.inner.stats(index)?))
    }

    pub fn face_indexed_file_ids(
        &self,
        minimum_ml_version: i64,
    ) -> Result<HashMap<i64, i64>, MlDbError> {
        Ok(self.inner.db().face_indexed_file_ids(minimum_ml_version)?)
    }

    pub fn get_cover_face_for_person(
        &self,
        recent_file_id: i64,
        person_id: Option<String>,
        avatar_face_id: Option<String>,
        cluster_id: Option<String>,
    ) -> Result<Option<FaceWithoutEmbedding>, MlDbError> {
        Ok(self.inner.db().get_cover_face_for_person(
            recent_file_id,
            person_id.as_deref(),
            avatar_face_id.as_deref(),
            cluster_id.as_deref(),
        )?)
    }

    pub fn get_faces_for_given_file_id(
        &self,
        file_upload_id: i64,
    ) -> Result<Vec<FaceWithoutEmbedding>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_faces_for_given_file_id(file_upload_id)?)
    }

    pub fn get_errored_file_ids(&self) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_errored_file_ids()?
            .into_iter()
            .collect())
    }

    pub fn prune_resolved_face_error_results(&self, file_ids: Vec<i64>) -> Result<(), MlDbError> {
        Ok(self.inner.prune_resolved_face_error_results(&file_ids)?)
    }

    pub fn delete_face_index_for_files(&self, file_ids: Vec<i64>) -> Result<(), MlDbError> {
        Ok(self.inner.delete_face_index_for_files(&file_ids)?)
    }

    pub fn get_unclustered_face_count(&self) -> Result<i64, MlDbError> {
        Ok(self.inner.db().get_unclustered_face_count()?)
    }

    pub fn get_all_files_associated_with_all_clusters(
        &self,
        except_clusters: Option<Vec<String>>,
    ) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_all_files_associated_with_all_clusters(except_clusters.as_deref())?
            .into_iter()
            .collect())
    }

    pub fn get_fully_indexed_file_ids(&self) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_fully_indexed_file_ids(false)?
            .into_iter()
            .collect())
    }

    pub fn update_face_id_to_cluster_id(
        &self,
        face_id_to_cluster_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .update_face_id_to_cluster_id(&face_id_to_cluster_id)?)
    }

    pub fn cluster_id_to_face_count(&self) -> Result<HashMap<String, i64>, MlDbError> {
        Ok(self.inner.db().cluster_id_to_face_count()?)
    }

    pub fn get_bad_face_singleton_cluster_ids(&self) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_bad_face_singleton_cluster_ids()?)
    }

    pub fn get_cluster_to_face_ids(
        &self,
        cluster_ids: HashSet<String>,
    ) -> Result<HashMap<String, Vec<String>>, MlDbError> {
        Ok(self.inner.db().get_cluster_to_face_ids(&cluster_ids)?)
    }

    pub fn get_cluster_id_for_face_id(&self, face_id: String) -> Result<Option<String>, MlDbError> {
        Ok(self.inner.db().get_cluster_id_for_face_id(&face_id)?)
    }

    pub fn get_face_ids_for_cluster(&self, cluster_id: String) -> Result<Vec<String>, MlDbError> {
        Ok(self.inner.db().get_face_ids_for_cluster(&cluster_id)?)
    }

    pub fn get_face_ids_for_cluster_ordered_by_score(
        &self,
        cluster_id: String,
        limit: i64,
    ) -> Result<Vec<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_face_ids_for_cluster_ordered_by_score(&cluster_id, limit)?)
    }

    pub fn get_face_ids_to_cluster_ids(
        &self,
        face_ids: Vec<String>,
    ) -> Result<HashMap<String, Option<String>>, MlDbError> {
        Ok(self.inner.db().get_face_ids_to_cluster_ids(&face_ids)?)
    }

    pub fn get_file_id_to_cluster_ids(&self) -> Result<HashMap<i64, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_file_id_to_cluster_ids()?)
    }

    pub fn force_update_cluster_ids(
        &self,
        face_id_to_cluster_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .force_update_cluster_ids(&face_id_to_cluster_id)?)
    }

    pub fn remove_face_id_to_cluster_id(
        &self,
        face_id_to_cluster_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_face_id_to_cluster_id(&face_id_to_cluster_id)?)
    }

    pub fn get_file_id_to_cluster_id_set_for_cluster(
        &self,
        cluster_ids: HashSet<String>,
    ) -> Result<HashMap<i64, HashSet<String>>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_file_id_to_cluster_id_set_for_cluster(&cluster_ids)?)
    }

    pub fn get_clusters_for_memory_lane(
        &self,
        assigned: HashSet<String>,
    ) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_clusters_for_memory_lane(&assigned)?)
    }

    pub fn get_clusters_with_three_or_more_not_person_feedback(
        &self,
    ) -> Result<HashSet<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_clusters_with_three_or_more_not_person_feedback()?)
    }

    pub fn get_person_ignored_clusters(
        &self,
        person_id: String,
    ) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_person_ignored_clusters(&person_id)?)
    }

    pub fn get_person_to_rejected_suggestions(
        &self,
    ) -> Result<HashMap<String, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_person_to_rejected_suggestions()?)
    }

    pub fn get_person_cluster_ids(&self, person_id: String) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_person_cluster_ids(&person_id)?)
    }

    pub fn get_person_to_cluster_id_to_face_ids(
        &self,
    ) -> Result<HashMap<String, HashMap<String, HashSet<String>>>, MlDbError> {
        Ok(self.inner.db().get_person_to_cluster_id_to_face_ids()?)
    }

    pub fn get_person_to_cluster_ids(&self) -> Result<HashMap<String, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_person_to_cluster_ids()?)
    }

    pub fn get_face_ids_for_person(&self, person_id: String) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_face_ids_for_person(&person_id)?)
    }

    pub fn get_face_ids_for_person_ordered_by_score(
        &self,
        person_id: String,
        limit: i64,
    ) -> Result<Vec<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_face_ids_for_person_ordered_by_score(&person_id, limit)?)
    }

    pub fn ungroup_person(&self, person_id: String) -> Result<(), MlDbError> {
        Ok(self.inner.ungroup_person(&person_id)?)
    }

    pub fn assign_cluster_to_person(
        &self,
        person_id: String,
        cluster_id: String,
        source_cluster_id: String,
        face_id: Option<String>,
    ) -> Result<Vec<String>, MlDbError> {
        Ok(self.inner.claim_cluster_for_person(
            &person_id,
            &cluster_id,
            &source_cluster_id,
            face_id.as_deref(),
        )?)
    }

    pub fn bulk_capture_not_person_feedback(
        &self,
        cluster_to_person_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .bulk_capture_not_person_feedback(&cluster_to_person_id)?)
    }

    pub fn remove_not_person_feedback(
        &self,
        person_id: String,
        cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_not_person_feedback(&person_id, &cluster_id)?)
    }

    pub fn remove_cluster_to_person(
        &self,
        person_id: String,
        cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_cluster_to_person(&person_id, &cluster_id)?)
    }

    pub fn get_file_id_to_cluster_id_set(
        &self,
        person_id: String,
    ) -> Result<HashMap<i64, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_file_id_to_cluster_id_set(&person_id)?)
    }

    pub fn get_cluster_id_to_person_id(&self) -> Result<HashMap<String, String>, MlDbError> {
        Ok(self.inner.db().get_cluster_id_to_person_id()?)
    }

    pub fn drop_faces_feedback_tables(&self) -> Result<(), MlDbError> {
        Ok(self.inner.drop_faces_feedback_tables()?)
    }

    pub fn clip_indexed_file_with_version(&self) -> Result<HashMap<i64, i64>, MlDbError> {
        Ok(self.inner.db().clip_indexed_file_with_version()?)
    }

    pub fn get_clip_indexed_file_count(&self, minimum_ml_version: i64) -> Result<i64, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_clip_indexed_file_count(minimum_ml_version)?)
    }

    pub fn put_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: String,
        face_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .put_face_id_cached_for_person_or_cluster(&person_or_cluster_id, &face_id)?)
    }

    pub fn get_face_id_used_for_person_or_cluster(
        &self,
        person_or_cluster_id: String,
    ) -> Result<Option<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_face_id_used_for_person_or_cluster(&person_or_cluster_id)?)
    }

    pub fn remove_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_face_id_cached_for_person_or_cluster(&person_or_cluster_id)?)
    }
}

#[cfg(test)]
mod tests {
    use ente_vecdb::VecDbError;

    use super::{FillOutcome, FillReport, MlDbError, ml_db, ml_store};

    #[test]
    fn downgrade_errors_keep_the_bridge_variant_and_message() {
        let error = MlDbError::from(ml_db::Error::Downgrade {
            current: 16,
            target: 15,
        });
        assert!(matches!(
            error,
            MlDbError::Downgrade { message }
                if message == "currentVersion(16) cannot be greater than toVersion(15)"
        ));
    }

    #[test]
    fn other_errors_keep_the_bridge_variant_and_message() {
        let error = MlDbError::from(ml_db::Error::Invalid("invalid value".into()));
        assert!(matches!(
            error,
            MlDbError::Other { message } if message == "invalid value"
        ));
    }

    #[test]
    fn store_errors_wrapping_a_downgrade_keep_the_downgrade_variant() {
        let error = MlDbError::from(ml_store::Error::Database(ml_db::Error::Downgrade {
            current: 16,
            target: 15,
        }));
        assert!(matches!(
            error,
            MlDbError::Downgrade { message }
                if message == "currentVersion(16) cannot be greater than toVersion(15)"
        ));
    }

    #[test]
    fn store_index_errors_map_to_the_index_variant() {
        let error = MlDbError::from(ml_store::Error::Index(VecDbError::Closed));
        assert!(matches!(
            error,
            MlDbError::Index { message } if message == "vector db was deleted"
        ));
    }

    #[test]
    fn store_stale_clustering_errors_map_to_the_stale_variant() {
        let error = MlDbError::from(ml_store::Error::StaleClusteringRun);
        assert!(matches!(
            error,
            MlDbError::StaleClusteringRun { message }
                if message == "face clustering run is stale due to concurrent cluster changes"
        ));
    }

    #[test]
    fn other_store_errors_map_to_the_other_variant() {
        let error = MlDbError::from(ml_store::Error::InvalidArgument("bad path".into()));
        assert!(matches!(
            error,
            MlDbError::Other { message } if message == "bad path"
        ));
    }

    #[test]
    fn fill_reports_keep_their_outcome_and_counts() {
        let report = FillReport::from(ml_store::FillReport {
            outcome: FillOutcome::Superseded,
            rows: 3,
            indexed: 2,
            skipped: 1,
            resumed: true,
        });
        assert_eq!(report.outcome, FillOutcome::Superseded);
        assert_eq!((report.rows, report.indexed, report.skipped), (3, 2, 1));
        assert!(report.resumed);
    }

    #[test]
    fn graph_clustering_rejects_stale_epoch() {
        let directory = tempfile::tempdir().unwrap();
        let store = super::MlStore {
            inner: ml_store::MlStore::open(directory.path().join("ente.ml.db")).unwrap(),
        };
        let epoch = store.inner.current_cluster_mutation_epoch();
        store.inner.delete_face_index_for_files(&[1]).unwrap();
        assert!(matches!(
            store.cluster_faces_by_graph(
                vec![1],
                super::RegroupPolicy::WhenDue,
                None,
                Some(epoch),
                Default::default()
            ),
            Err(MlDbError::StaleClusteringRun { .. })
        ));
    }
}
