/**
 * Database types for the Rec Reports Supabase project (schema `public`).
 *
 * Produced by a one-off generator that reads information_schema.columns,
 * pg_proc, pg_enum and pg_constraint from a local Postgres built by
 * scripts/db/test-local.sh from supabase/migrations/. It is NOT output of the
 * Supabase CLI (`supabase gen types typescript`) and it was not produced by
 * @supabase/postgres-meta. Regenerate after every migration (the CLI command
 * against the migrated database is the source of truth once it is available),
 * and never edit by hand.
 */
export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[];

export type Database = {
  public: {
    Tables: {
      accounts: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          user_id: string
          disabled_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          user_id: string
          disabled_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          user_id?: string
          disabled_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "accounts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "accounts_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      acknowledgments: {
        Row: {
          id: string
          organization_id: string
          notice_id: string
          person_id: string
          acknowledged_at: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          notice_id: string
          person_id: string
          acknowledged_at?: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          notice_id?: string
          person_id?: string
          acknowledged_at?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "acknowledgments_notice_id_organization_id_fkey"
            columns: ["notice_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "notices"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "acknowledgments_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "acknowledgments_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      asset_categories: {
        Row: {
          id: string
          organization_id: string
          key: string
          label: string
          sort_order: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          key: string
          label: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          key?: string
          label?: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "asset_categories_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      assets: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string | null
          category_id: string
          name: string
          tag: string | null
          make: string | null
          model: string | null
          serial: string | null
          installed_on: string | null
          status: string
          out_of_service_reason: string | null
          status_changed_at: string | null
          lendable: boolean
          loan_minutes: number | null
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id?: string | null
          category_id: string
          name: string
          tag?: string | null
          make?: string | null
          model?: string | null
          serial?: string | null
          installed_on?: string | null
          status?: string
          out_of_service_reason?: string | null
          status_changed_at?: string | null
          lendable?: boolean
          loan_minutes?: number | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string | null
          category_id?: string
          name?: string
          tag?: string | null
          make?: string | null
          model?: string | null
          serial?: string | null
          installed_on?: string | null
          status?: string
          out_of_service_reason?: string | null
          status_changed_at?: string | null
          lendable?: boolean
          loan_minutes?: number | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assets_category_id_organization_id_fkey"
            columns: ["category_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "asset_categories"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "assets_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "assets_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "assets_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assets_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      audit_log: {
        Row: {
          id: number
          occurred_at: string
          transaction_id: number
          organization_id: string | null
          location_id: string | null
          actor_user_id: string | null
          actor_person_id: string | null
          actor_role: string
          action: string
          table_schema: string
          table_name: string
          row_id: string | null
          old_row: Json | null
          new_row: Json | null
          changed_columns: string[] | null
        }
        Insert: {
          id?: number
          occurred_at?: string
          transaction_id?: number
          organization_id?: string | null
          location_id?: string | null
          actor_user_id?: string | null
          actor_person_id?: string | null
          actor_role: string
          action: string
          table_schema: string
          table_name: string
          row_id?: string | null
          old_row?: Json | null
          new_row?: Json | null
          changed_columns?: string[] | null
        }
        Update: {
          id?: number
          occurred_at?: string
          transaction_id?: number
          organization_id?: string | null
          location_id?: string | null
          actor_user_id?: string | null
          actor_person_id?: string | null
          actor_role?: string
          action?: string
          table_schema?: string
          table_name?: string
          row_id?: string | null
          old_row?: Json | null
          new_row?: Json | null
          changed_columns?: string[] | null
        }
        Relationships: [
        ]
      }
      availability: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          day_of_week: number
          start_time: string
          end_time: string
          kind: string
          effective_from: string | null
          effective_to: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          day_of_week: number
          start_time: string
          end_time: string
          kind: string
          effective_from?: string | null
          effective_to?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          day_of_week?: number
          start_time?: string
          end_time?: string
          kind?: string
          effective_from?: string | null
          effective_to?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "availability_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "availability_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      booking_coverage_alerts: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          booking_id: string
          position_id: string
          booking_start_at: string
          required: number
          scheduled: number
          event_id: string
          cleared_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          booking_id: string
          position_id: string
          booking_start_at: string
          required: number
          scheduled: number
          event_id: string
          cleared_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          booking_id?: string
          position_id?: string
          booking_start_at?: string
          required?: number
          scheduled?: number
          event_id?: string
          cleared_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "booking_coverage_alerts_booking_id_organization_id_locatio_fkey"
            columns: ["booking_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "bookings"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "booking_coverage_alerts_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_coverage_alerts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "booking_coverage_alerts_position_id_organization_id_fkey"
            columns: ["position_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "positions"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      lost_found_settings: {
        Row: {
          location_id: string
          organization_id: string
          hold_days: number
          created_at: string
          updated_at: string
        }
        Insert: {
          location_id: string
          organization_id: string
          hold_days?: number
          created_at?: string
          updated_at?: string
        }
        Update: {
          location_id?: string
          organization_id?: string
          hold_days?: number
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "lost_found_settings_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: true
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "lost_found_settings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      lost_items: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string | null
          category: string
          description: string
          found_place: string | null
          kept_at: string | null
          found_at: string
          recorded_by_person_id: string
          client_submission_id: string
          status: string
          disposal: string | null
          returned_to: string | null
          closing_note: string | null
          closed_at: string | null
          closed_by_person_id: string | null
          reopened_count: number
          earlier_closings: Json
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id?: string | null
          category: string
          description: string
          found_place?: string | null
          kept_at?: string | null
          found_at: string
          recorded_by_person_id: string
          client_submission_id: string
          status?: string
          disposal?: string | null
          returned_to?: string | null
          closing_note?: string | null
          closed_at?: string | null
          closed_by_person_id?: string | null
          reopened_count?: number
          earlier_closings?: Json
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string | null
          category?: string
          description?: string
          found_place?: string | null
          kept_at?: string | null
          found_at?: string
          recorded_by_person_id?: string
          client_submission_id?: string
          status?: string
          disposal?: string | null
          returned_to?: string | null
          closing_note?: string | null
          closed_at?: string | null
          closed_by_person_id?: string | null
          reopened_count?: number
          earlier_closings?: Json
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "lost_items_closed_by_person_id_organization_id_fkey"
            columns: ["closed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "lost_items_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "lost_items_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "lost_items_recorded_by_person_id_organization_id_fkey"
            columns: ["recorded_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "lost_items_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      asset_checkouts: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          asset_id: string
          borrower_kind: string
          borrower_name: string
          borrower_contact: string | null
          checked_out_at: string
          checked_out_by_person_id: string
          due_at: string
          returned_at: string | null
          returned_by_person_id: string | null
          return_condition: string | null
          return_note: string | null
          client_submission_id: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          asset_id: string
          borrower_kind: string
          borrower_name: string
          borrower_contact?: string | null
          checked_out_at?: string
          checked_out_by_person_id: string
          due_at: string
          returned_at?: string | null
          returned_by_person_id?: string | null
          return_condition?: string | null
          return_note?: string | null
          client_submission_id: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          asset_id?: string
          borrower_kind?: string
          borrower_name?: string
          borrower_contact?: string | null
          checked_out_at?: string
          checked_out_by_person_id?: string
          due_at?: string
          returned_at?: string | null
          returned_by_person_id?: string | null
          return_condition?: string | null
          return_note?: string | null
          client_submission_id?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "asset_checkouts_asset_id_organization_id_location_id_fkey"
            columns: ["asset_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "assets"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "asset_checkouts_checked_out_by_person_id_organization_id_fkey"
            columns: ["checked_out_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "asset_checkouts_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "asset_checkouts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "asset_checkouts_returned_by_person_id_organization_id_fkey"
            columns: ["returned_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      reminders: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          title: string
          body: string | null
          audience: string
          job_title_id: string | null
          repeats: string
          days_of_week: number[] | null
          day_of_month: number | null
          at_time: string
          screen: string | null
          status: string
          starts_at: string
          created_by_person_id: string | null
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          title: string
          body?: string | null
          audience: string
          job_title_id?: string | null
          repeats: string
          days_of_week?: number[] | null
          day_of_month?: number | null
          at_time: string
          screen?: string | null
          status?: string
          starts_at?: string
          created_by_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          title?: string
          body?: string | null
          audience?: string
          job_title_id?: string | null
          repeats?: string
          days_of_week?: number[] | null
          day_of_month?: number | null
          at_time?: string
          screen?: string | null
          status?: string
          starts_at?: string
          created_by_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "reminders_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "reminders_job_title_id_organization_id_fkey"
            columns: ["job_title_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "job_titles"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "reminders_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "reminders_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      reminder_runs: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          reminder_id: string
          due_at: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          reminder_id: string
          due_at: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          reminder_id?: string
          due_at?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "reminder_runs_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "reminder_runs_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "reminder_runs_reminder_id_organization_id_location_id_fkey"
            columns: ["reminder_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "reminders"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      rink_addon_grants: {
        Row: {
          organization_id: string
          allowed: boolean
          allowed_at: string | null
          withdrawn_at: string | null
          changed_by_user_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          organization_id: string
          allowed?: boolean
          allowed_at?: string | null
          withdrawn_at?: string | null
          changed_by_user_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          organization_id?: string
          allowed?: boolean
          allowed_at?: string | null
          withdrawn_at?: string | null
          changed_by_user_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "rink_addon_grants_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      rink_links: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          state: string
          rink_ref: string
          rink_name: string
          linked_by_person_id: string | null
          rink_confirmed_at: string | null
          work_order_kinds: string[]
          ended_at: string | null
          ended_by_person_id: string | null
          ended_reason: string | null
          rink_told_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id: string
          organization_id: string
          location_id: string
          state?: string
          rink_ref: string
          rink_name: string
          linked_by_person_id?: string | null
          rink_confirmed_at?: string | null
          work_order_kinds?: string[]
          ended_at?: string | null
          ended_by_person_id?: string | null
          ended_reason?: string | null
          rink_told_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          state?: string
          rink_ref?: string
          rink_name?: string
          linked_by_person_id?: string | null
          rink_confirmed_at?: string | null
          work_order_kinds?: string[]
          ended_at?: string | null
          ended_by_person_id?: string | null
          ended_reason?: string | null
          rink_told_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "rink_links_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "rink_links_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      rink_link_counts: {
        Row: {
          link_id: string
          organization_id: string
          location_id: string
          module: string
          needs_attention: number
          missed_logs: number
          received_at: string
        }
        Insert: {
          link_id: string
          organization_id: string
          location_id: string
          module: string
          needs_attention: number
          missed_logs: number
          received_at?: string
        }
        Update: {
          link_id?: string
          organization_id?: string
          location_id?: string
          module?: string
          needs_attention?: number
          missed_logs?: number
          received_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "rink_link_counts_link_id_organization_id_location_id_fkey"
            columns: ["link_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "rink_links"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      rink_alerts: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          link_id: string
          remote_id: string
          kind: string
          module: string
          tile: string
          occurred_at: string
          received_at: string
          event_id: string | null
          events_capped: boolean
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          link_id: string
          remote_id: string
          kind: string
          module: string
          tile: string
          occurred_at: string
          received_at?: string
          event_id?: string | null
          events_capped?: boolean
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          link_id?: string
          remote_id?: string
          kind?: string
          module?: string
          tile?: string
          occurred_at?: string
          received_at?: string
          event_id?: string | null
          events_capped?: boolean
        }
        Relationships: [
          {
            foreignKeyName: "rink_alerts_link_id_organization_id_location_id_fkey"
            columns: ["link_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "rink_links"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      shift_calendar_feeds: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          turned_on: boolean
          token_hash: string | null
          issued_at: string | null
          turned_off_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          turned_on?: boolean
          token_hash?: string | null
          issued_at?: string | null
          turned_off_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          turned_on?: boolean
          token_hash?: string | null
          issued_at?: string | null
          turned_off_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "shift_calendar_feeds_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "shift_calendar_feeds_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: true
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      facility_public_links: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          kind: string
          turned_on: boolean
          token_hash: string | null
          show_public_titles: boolean
          days_ahead: number
          issued_at: string | null
          issued_by_person_id: string | null
          turned_off_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          kind: string
          turned_on?: boolean
          token_hash?: string | null
          show_public_titles?: boolean
          days_ahead?: number
          issued_at?: string | null
          issued_by_person_id?: string | null
          turned_off_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          kind?: string
          turned_on?: boolean
          token_hash?: string | null
          show_public_titles?: boolean
          days_ahead?: number
          issued_at?: string | null
          issued_by_person_id?: string | null
          turned_off_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "facility_public_links_issued_by_person_id_organization_id_fkey"
            columns: ["issued_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "facility_public_links_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "facility_public_links_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      booking_series: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string
          title: string
          kind: string
          days_of_week: number[]
          start_time: string
          duration_minutes: number
          setup_minutes: number
          cleanup_minutes: number
          starts_on: string
          ends_on: string
          contact_name: string | null
          contact_note: string | null
          public_title: string | null
          booking_count: number
          skipped_clash_dates: string[]
          skipped_closed_dates: string[]
          skipped_dst_dates: string[]
          cancelled_from: string | null
          hours_override: boolean
          created_by_person_id: string
          client_submission_id: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id: string
          title: string
          kind: string
          days_of_week: number[]
          start_time: string
          duration_minutes: number
          setup_minutes?: number
          cleanup_minutes?: number
          starts_on: string
          ends_on: string
          contact_name?: string | null
          contact_note?: string | null
          public_title?: string | null
          booking_count?: number
          skipped_clash_dates?: string[]
          skipped_closed_dates?: string[]
          skipped_dst_dates?: string[]
          cancelled_from?: string | null
          hours_override?: boolean
          created_by_person_id: string
          client_submission_id: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string
          title?: string
          kind?: string
          days_of_week?: number[]
          start_time?: string
          duration_minutes?: number
          setup_minutes?: number
          cleanup_minutes?: number
          starts_on?: string
          ends_on?: string
          contact_name?: string | null
          contact_note?: string | null
          public_title?: string | null
          booking_count?: number
          skipped_clash_dates?: string[]
          skipped_closed_dates?: string[]
          skipped_dst_dates?: string[]
          cancelled_from?: string | null
          hours_override?: boolean
          created_by_person_id?: string
          client_submission_id?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "booking_series_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_series_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_series_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "booking_series_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      booking_space_holds: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          booking_id: string
          space_id: string
          held_range: unknown
          active: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          booking_id: string
          space_id: string
          held_range: unknown
          active?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          booking_id?: string
          space_id?: string
          held_range?: unknown
          active?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "booking_space_holds_booking_id_organization_id_location_id_fkey"
            columns: ["booking_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "bookings"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "booking_space_holds_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_space_holds_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "booking_space_holds_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      booking_task_templates: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          booking_kind: string
          task_template_id: string
          anchor: string
          offset_minutes: number
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          booking_kind: string
          task_template_id: string
          anchor: string
          offset_minutes: number
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          booking_kind?: string
          task_template_id?: string
          anchor?: string
          offset_minutes?: number
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "booking_task_templates_created_by_person_id_organization_i_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_task_templates_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_task_templates_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "booking_task_templates_task_template_id_organization_id_fkey"
            columns: ["task_template_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "task_templates"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      bookings: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string
          series_id: string | null
          title: string
          kind: string
          start_at: string
          end_at: string
          setup_minutes: number
          cleanup_minutes: number
          status: string
          contact_name: string | null
          contact_note: string | null
          public_title: string | null
          program_session_id: string | null
          hours_override: boolean
          created_by_person_id: string | null
          cancelled_at: string | null
          cancelled_by_person_id: string | null
          confirmed_event_id: string | null
          client_submission_id: string | null
          created_at: string
          source: string
          import_source_id: string | null
          import_uid: string | null
          import_occurrence_start: string | null
          import_place: string | null
          import_clash: boolean
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id: string
          series_id?: string | null
          title: string
          kind: string
          start_at: string
          end_at: string
          setup_minutes?: number
          cleanup_minutes?: number
          status?: string
          contact_name?: string | null
          contact_note?: string | null
          public_title?: string | null
          program_session_id?: string | null
          hours_override?: boolean
          created_by_person_id?: string | null
          cancelled_at?: string | null
          cancelled_by_person_id?: string | null
          confirmed_event_id?: string | null
          client_submission_id?: string | null
          created_at?: string
          source?: string
          import_source_id?: string | null
          import_uid?: string | null
          import_occurrence_start?: string | null
          import_place?: string | null
          import_clash?: boolean
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string
          series_id?: string | null
          title?: string
          kind?: string
          start_at?: string
          end_at?: string
          setup_minutes?: number
          cleanup_minutes?: number
          status?: string
          contact_name?: string | null
          contact_note?: string | null
          public_title?: string | null
          program_session_id?: string | null
          hours_override?: boolean
          created_by_person_id?: string | null
          cancelled_at?: string | null
          cancelled_by_person_id?: string | null
          confirmed_event_id?: string | null
          client_submission_id?: string | null
          created_at?: string
          source?: string
          import_source_id?: string | null
          import_uid?: string | null
          import_occurrence_start?: string | null
          import_place?: string | null
          import_clash?: boolean
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "bookings_cancelled_by_person_id_organization_id_fkey"
            columns: ["cancelled_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "bookings_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "bookings_import_source_id_organization_id_location_id_fkey"
            columns: ["import_source_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "schedule_import_sources"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "bookings_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "bookings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bookings_series_id_organization_id_location_id_fkey"
            columns: ["series_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "booking_series"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "bookings_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      checklist_assignments: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          template_id: string
          space_id: string | null
          days_of_week: number[]
          due_time: string
          window_minutes: number
          job_title_id: string | null
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          template_id: string
          space_id?: string | null
          days_of_week: number[]
          due_time: string
          window_minutes: number
          job_title_id?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          template_id?: string
          space_id?: string | null
          days_of_week?: number[]
          due_time?: string
          window_minutes?: number
          job_title_id?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "checklist_assignments_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "checklist_assignments_job_title_id_organization_id_fkey"
            columns: ["job_title_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "job_titles"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "checklist_assignments_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "checklist_assignments_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "checklist_assignments_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "checklist_assignments_template_id_organization_id_fkey"
            columns: ["template_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "form_templates"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      checklist_missed_alerts: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          run_id: string
          due_at: string
          on_duty_person_ids: string[]
          event_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          run_id: string
          due_at: string
          on_duty_person_ids?: string[]
          event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          run_id?: string
          due_at?: string
          on_duty_person_ids?: string[]
          event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "checklist_missed_alerts_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "checklist_missed_alerts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "checklist_missed_alerts_run_id_organization_id_location_id_fkey"
            columns: ["run_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "checklist_runs"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      checklist_runs: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          assignment_id: string | null
          template_version_id: string
          space_id: string | null
          due_at: string | null
          opens_at: string | null
          status: string
          answers: Json | null
          failed_keys: string[]
          completed_by_person_id: string | null
          completed_at: string | null
          missed_at: string | null
          client_submission_id: string | null
          completed_late: boolean
          events_capped: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          assignment_id?: string | null
          template_version_id: string
          space_id?: string | null
          due_at?: string | null
          opens_at?: string | null
          status?: string
          answers?: Json | null
          failed_keys?: string[]
          completed_by_person_id?: string | null
          completed_at?: string | null
          missed_at?: string | null
          client_submission_id?: string | null
          completed_late?: boolean
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          assignment_id?: string | null
          template_version_id?: string
          space_id?: string | null
          due_at?: string | null
          opens_at?: string | null
          status?: string
          answers?: Json | null
          failed_keys?: string[]
          completed_by_person_id?: string | null
          completed_at?: string | null
          missed_at?: string | null
          client_submission_id?: string | null
          completed_late?: boolean
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "checklist_runs_assignment_id_organization_id_location_id_fkey"
            columns: ["assignment_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "checklist_assignments"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "checklist_runs_completed_by_person_id_organization_id_fkey"
            columns: ["completed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "checklist_runs_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "checklist_runs_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "checklist_runs_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "checklist_runs_template_version_id_organization_id_fkey"
            columns: ["template_version_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "form_template_versions"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      coverage_rules: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string | null
          space_kind_id: string | null
          booking_kind: string | null
          position_id: string
          min_staff: number
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id?: string | null
          space_kind_id?: string | null
          booking_kind?: string | null
          position_id: string
          min_staff: number
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string | null
          space_kind_id?: string | null
          booking_kind?: string | null
          position_id?: string
          min_staff?: number
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "coverage_rules_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "coverage_rules_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "coverage_rules_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "coverage_rules_position_id_organization_id_fkey"
            columns: ["position_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "positions"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "coverage_rules_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "coverage_rules_space_kind_id_organization_id_fkey"
            columns: ["space_kind_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "space_kinds"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      daily_log_categories: {
        Row: {
          id: string
          organization_id: string
          key: string
          label: string
          sort_order: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          key: string
          label: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          key?: string
          label?: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "daily_log_categories_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      daily_log_entries: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          business_date: string
          space_id: string | null
          author_person_id: string
          category_id: string
          body: string
          is_handoff: boolean
          corrects_entry_id: string | null
          client_submission_id: string
          events_capped: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          business_date: string
          space_id?: string | null
          author_person_id: string
          category_id: string
          body: string
          is_handoff?: boolean
          corrects_entry_id?: string | null
          client_submission_id: string
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          business_date?: string
          space_id?: string | null
          author_person_id?: string
          category_id?: string
          body?: string
          is_handoff?: boolean
          corrects_entry_id?: string | null
          client_submission_id?: string
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "daily_log_entries_author_person_id_organization_id_fkey"
            columns: ["author_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "daily_log_entries_category_id_organization_id_fkey"
            columns: ["category_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "daily_log_categories"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "daily_log_entries_corrects_entry_id_organization_id_locati_fkey"
            columns: ["corrects_entry_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "daily_log_entries"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "daily_log_entries_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "daily_log_entries_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "daily_log_entries_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      daily_log_reads: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          entry_id: string
          person_id: string
          read_at: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          entry_id: string
          person_id: string
          read_at?: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          entry_id?: string
          person_id?: string
          read_at?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "daily_log_reads_entry_id_organization_id_location_id_fkey"
            columns: ["entry_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "daily_log_entries"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "daily_log_reads_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "daily_log_reads_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "daily_log_reads_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      form_template_versions: {
        Row: {
          id: string
          organization_id: string
          template_id: string
          version: number
          fields: Json
          status: string
          published_at: string | null
          published_by_person_id: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          template_id: string
          version: number
          fields?: Json
          status?: string
          published_at?: string | null
          published_by_person_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          template_id?: string
          version?: number
          fields?: Json
          status?: string
          published_at?: string | null
          published_by_person_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "form_template_versions_created_by_person_id_organization_i_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "form_template_versions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "form_template_versions_published_by_person_id_organization_fkey"
            columns: ["published_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "form_template_versions_template_id_organization_id_fkey"
            columns: ["template_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "form_templates"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      form_templates: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          kind: string
          name: string
          archived_at: string | null
          created_by_person_id: string | null
          starter_key: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          kind: string
          name: string
          archived_at?: string | null
          created_by_person_id?: string | null
          starter_key?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          kind?: string
          name?: string
          archived_at?: string | null
          created_by_person_id?: string | null
          starter_key?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "form_templates_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "form_templates_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "form_templates_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      headcount_points: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string
          label: string
          times: string[] | null
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id: string
          label: string
          times?: string[] | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string
          label?: string
          times?: string[] | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "headcount_points_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "headcount_points_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "headcount_points_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "headcount_points_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      headcounts: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string
          point_id: string | null
          counted_at: string
          count: number
          capacity: number | null
          over_capacity: boolean
          entered_by_person_id: string
          note: string | null
          client_submission_id: string
          events_capped: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id: string
          point_id?: string | null
          counted_at: string
          count: number
          capacity?: number | null
          over_capacity?: boolean
          entered_by_person_id: string
          note?: string | null
          client_submission_id: string
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string
          point_id?: string | null
          counted_at?: string
          count?: number
          capacity?: number | null
          over_capacity?: boolean
          entered_by_person_id?: string
          note?: string | null
          client_submission_id?: string
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "headcounts_entered_by_person_id_organization_id_fkey"
            columns: ["entered_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "headcounts_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "headcounts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "headcounts_point_id_organization_id_location_id_space_id_fkey"
            columns: ["point_id", "organization_id", "location_id", "space_id"]
            isOneToOne: false
            referencedRelation: "headcount_points"
            referencedColumns: ["id", "organization_id", "location_id", "space_id"]
          },
          {
            foreignKeyName: "headcounts_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      incident_history: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          incident_id: string
          kind: string
          actor_person_id: string | null
          from_status: string | null
          to_status: string | null
          body: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          incident_id: string
          kind: string
          actor_person_id?: string | null
          from_status?: string | null
          to_status?: string | null
          body?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          incident_id?: string
          kind?: string
          actor_person_id?: string | null
          from_status?: string | null
          to_status?: string | null
          body?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "incident_history_actor_person_id_organization_id_fkey"
            columns: ["actor_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incident_history_incident_id_organization_id_location_id_fkey"
            columns: ["incident_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "incidents"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "incident_history_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incident_history_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      incident_lookups: {
        Row: {
          id: string
          organization_id: string
          kind: string
          key: string
          label: string
          sort_order: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          kind: string
          key: string
          label: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          kind?: string
          key?: string
          label?: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "incident_lookups_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      incident_parties: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          incident_id: string
          position: number
          role: string
          name: string
          phone: string | null
          email: string | null
          is_minor: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          incident_id: string
          position: number
          role: string
          name: string
          phone?: string | null
          email?: string | null
          is_minor?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          incident_id?: string
          position?: number
          role?: string
          name?: string
          phone?: string | null
          email?: string | null
          is_minor?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "incident_parties_incident_id_organization_id_location_id_fkey"
            columns: ["incident_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "incidents"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "incident_parties_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incident_parties_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      incident_sensitive_details: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          incident_id: string
          incident_kind: string
          injured_name: string
          injured_age: number | null
          is_minor: boolean
          guardian_name: string | null
          guardian_phone: string | null
          body_parts: string[]
          injury_types: string[]
          treatment_level: string
          ems_called: boolean
          aed_used: boolean
          care_refused: boolean
          description: string
          is_staff_injury: boolean
          employee_person_id: string | null
          reported_to_supervisor_at: string | null
          lost_time: boolean | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          incident_id: string
          incident_kind?: string
          injured_name: string
          injured_age?: number | null
          is_minor: boolean
          guardian_name?: string | null
          guardian_phone?: string | null
          body_parts: string[]
          injury_types: string[]
          treatment_level: string
          ems_called?: boolean
          aed_used?: boolean
          care_refused?: boolean
          description: string
          is_staff_injury?: boolean
          employee_person_id?: string | null
          reported_to_supervisor_at?: string | null
          lost_time?: boolean | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          incident_id?: string
          incident_kind?: string
          injured_name?: string
          injured_age?: number | null
          is_minor?: boolean
          guardian_name?: string | null
          guardian_phone?: string | null
          body_parts?: string[]
          injury_types?: string[]
          treatment_level?: string
          ems_called?: boolean
          aed_used?: boolean
          care_refused?: boolean
          description?: string
          is_staff_injury?: boolean
          employee_person_id?: string | null
          reported_to_supervisor_at?: string | null
          lost_time?: boolean | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "incident_sensitive_details_employee_person_id_organization_fkey"
            columns: ["employee_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incident_sensitive_details_incident_id_organization_id_loc_fkey"
            columns: ["incident_id", "organization_id", "location_id", "incident_kind"]
            isOneToOne: false
            referencedRelation: "incidents"
            referencedColumns: ["id", "organization_id", "location_id", "kind"]
          },
          {
            foreignKeyName: "incident_sensitive_details_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incident_sensitive_details_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      incidents: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          kind: string
          space_id: string | null
          occurred_at: string
          reported_by_person_id: string
          incident_type_id: string | null
          severity_id: string | null
          activity_id: string | null
          summary: string
          form_template_version_id: string | null
          answers: Json | null
          status: string
          status_changed_at: string | null
          status_changed_by_person_id: string | null
          client_submission_id: string
          events_capped: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          kind: string
          space_id?: string | null
          occurred_at: string
          reported_by_person_id: string
          incident_type_id?: string | null
          severity_id?: string | null
          activity_id?: string | null
          summary: string
          form_template_version_id?: string | null
          answers?: Json | null
          status?: string
          status_changed_at?: string | null
          status_changed_by_person_id?: string | null
          client_submission_id: string
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          kind?: string
          space_id?: string | null
          occurred_at?: string
          reported_by_person_id?: string
          incident_type_id?: string | null
          severity_id?: string | null
          activity_id?: string | null
          summary?: string
          form_template_version_id?: string | null
          answers?: Json | null
          status?: string
          status_changed_at?: string | null
          status_changed_by_person_id?: string | null
          client_submission_id?: string
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "incidents_activity_id_organization_id_fkey"
            columns: ["activity_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "incident_lookups"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incidents_form_template_version_id_organization_id_fkey"
            columns: ["form_template_version_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "form_template_versions"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incidents_incident_type_id_organization_id_fkey"
            columns: ["incident_type_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "incident_lookups"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incidents_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incidents_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "incidents_reported_by_person_id_organization_id_fkey"
            columns: ["reported_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incidents_severity_id_organization_id_fkey"
            columns: ["severity_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "incident_lookups"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incidents_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "incidents_status_changed_by_person_id_organization_id_fkey"
            columns: ["status_changed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      job_titles: {
        Row: {
          id: string
          organization_id: string
          name: string
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          name: string
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          name?: string
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "job_titles_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      location_modules: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          module_key: string
          enabled: boolean
          updated_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          module_key: string
          enabled: boolean
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          module_key?: string
          enabled?: boolean
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "location_modules_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "location_modules_module_key_fkey"
            columns: ["module_key"]
            isOneToOne: false
            referencedRelation: "modules"
            referencedColumns: ["key"]
          },
          {
            foreignKeyName: "location_modules_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "location_modules_updated_by_person_id_organization_id_fkey"
            columns: ["updated_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      locations: {
        Row: {
          id: string
          organization_id: string
          name: string
          code: string | null
          timezone: string
          address: string | null
          phone: string | null
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          name: string
          code?: string | null
          timezone: string
          address?: string | null
          phone?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          name?: string
          code?: string | null
          timezone?: string
          address?: string | null
          phone?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "locations_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      maintenance_plans: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          asset_id: string
          title: string
          interval_count: number
          interval_unit: string
          next_due_on: string
          anchor_on: string
          priority: string
          default_assignee_person_id: string | null
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          asset_id: string
          title: string
          interval_count: number
          interval_unit: string
          next_due_on: string
          anchor_on?: string
          priority?: string
          default_assignee_person_id?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          asset_id?: string
          title?: string
          interval_count?: number
          interval_unit?: string
          next_due_on?: string
          anchor_on?: string
          priority?: string
          default_assignee_person_id?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "maintenance_plans_asset_id_organization_id_location_id_fkey"
            columns: ["asset_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "assets"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "maintenance_plans_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "maintenance_plans_default_assignee_person_id_organization__fkey"
            columns: ["default_assignee_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "maintenance_plans_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "maintenance_plans_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      maintenance_requests: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string | null
          asset_id: string | null
          summary: string
          urgency: string
          status: string
          decline_reason: string | null
          work_order_id: string | null
          reported_by_person_id: string
          client_submission_id: string
          events_capped: boolean
          triaged_at: string | null
          triaged_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id?: string | null
          asset_id?: string | null
          summary: string
          urgency?: string
          status?: string
          decline_reason?: string | null
          work_order_id?: string | null
          reported_by_person_id: string
          client_submission_id: string
          events_capped?: boolean
          triaged_at?: string | null
          triaged_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string | null
          asset_id?: string | null
          summary?: string
          urgency?: string
          status?: string
          decline_reason?: string | null
          work_order_id?: string | null
          reported_by_person_id?: string
          client_submission_id?: string
          events_capped?: boolean
          triaged_at?: string | null
          triaged_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "maintenance_requests_asset_id_organization_id_location_id_fkey"
            columns: ["asset_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "assets"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "maintenance_requests_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "maintenance_requests_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "maintenance_requests_reported_by_person_id_organization_id_fkey"
            columns: ["reported_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "maintenance_requests_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "maintenance_requests_triaged_by_person_id_organization_id_fkey"
            columns: ["triaged_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "maintenance_requests_work_order_fkey"
            columns: ["work_order_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "work_orders"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      message_recipients: {
        Row: {
          id: string
          organization_id: string
          message_id: string
          person_id: string
          read_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          message_id: string
          person_id: string
          read_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          message_id?: string
          person_id?: string
          read_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "message_recipients_message_id_organization_id_fkey"
            columns: ["message_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "messages"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "message_recipients_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "message_recipients_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      messages: {
        Row: {
          id: string
          organization_id: string
          sender_person_id: string
          body: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          sender_person_id: string
          body: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          sender_person_id?: string
          body?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "messages_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "messages_sender_person_id_organization_id_fkey"
            columns: ["sender_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      modules: {
        Row: {
          key: string
          name: string
          sort_order: number
          created_at: string
          updated_at: string
        }
        Insert: {
          key: string
          name: string
          sort_order?: number
          created_at?: string
          updated_at?: string
        }
        Update: {
          key?: string
          name?: string
          sort_order?: number
          created_at?: string
          updated_at?: string
        }
        Relationships: [
        ]
      }
      notice_audiences: {
        Row: {
          id: string
          organization_id: string
          notice_id: string
          location_id: string | null
          job_title_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          notice_id: string
          location_id?: string | null
          job_title_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          notice_id?: string
          location_id?: string | null
          job_title_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "notice_audiences_job_title_id_organization_id_fkey"
            columns: ["job_title_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "job_titles"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notice_audiences_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notice_audiences_notice_id_organization_id_fkey"
            columns: ["notice_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "notices"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notice_audiences_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      notices: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          title: string
          body: string
          urgency: string
          requires_acknowledgment: boolean
          publish_at: string | null
          expires_at: string | null
          status: string
          author_person_id: string | null
          published_at: string | null
          published_by_person_id: string | null
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          title: string
          body: string
          urgency?: string
          requires_acknowledgment?: boolean
          publish_at?: string | null
          expires_at?: string | null
          status?: string
          author_person_id?: string | null
          published_at?: string | null
          published_by_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          title?: string
          body?: string
          urgency?: string
          requires_acknowledgment?: boolean
          publish_at?: string | null
          expires_at?: string | null
          status?: string
          author_person_id?: string | null
          published_at?: string | null
          published_by_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "notices_author_person_id_organization_id_fkey"
            columns: ["author_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notices_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notices_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "notices_published_by_person_id_organization_id_fkey"
            columns: ["published_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      notification_deliveries: {
        Row: {
          id: string
          organization_id: string
          notification_id: string
          person_id: string
          channel: string
          status: string
          attempts: number
          next_attempt_at: string
          locked_at: string | null
          locked_by: string | null
          lock_expires_at: string | null
          provider_message_id: string | null
          last_error: string | null
          sent_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          notification_id: string
          person_id: string
          channel: string
          status?: string
          attempts?: number
          next_attempt_at?: string
          locked_at?: string | null
          locked_by?: string | null
          lock_expires_at?: string | null
          provider_message_id?: string | null
          last_error?: string | null
          sent_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          notification_id?: string
          person_id?: string
          channel?: string
          status?: string
          attempts?: number
          next_attempt_at?: string
          locked_at?: string | null
          locked_by?: string | null
          lock_expires_at?: string | null
          provider_message_id?: string | null
          last_error?: string | null
          sent_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "notification_deliveries_notification_id_organization_id_fkey"
            columns: ["notification_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "notifications"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "notification_deliveries_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "notification_deliveries_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      notification_preferences: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          channel: string
          enabled: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          channel: string
          enabled?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          channel?: string
          enabled?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "notification_preferences_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "notification_preferences_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      notifications: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          kind: string
          title: string
          body: string | null
          link_path: string | null
          source_table: string | null
          source_id: string | null
          source_event_id: string
          urgency: string
          read_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          kind: string
          title: string
          body?: string | null
          link_path?: string | null
          source_table?: string | null
          source_id?: string | null
          source_event_id: string
          urgency?: string
          read_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          kind?: string
          title?: string
          body?: string | null
          link_path?: string | null
          source_table?: string | null
          source_id?: string | null
          source_event_id?: string
          urgency?: string
          read_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "notifications_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "notifications_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      organization_settings: {
        Row: {
          id: string
          organization_id: string
          default_timezone: string
          week_starts_on: number
          settings: Json
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          default_timezone?: string
          week_starts_on?: number
          settings?: Json
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          default_timezone?: string
          week_starts_on?: number
          settings?: Json
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "organization_settings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      organizations: {
        Row: {
          id: string
          name: string
          slug: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          name: string
          slug: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          name?: string
          slug?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
        ]
      }
      outbox_event_handlers: {
        Row: {
          event_id: string
          handler: string
          organization_id: string
          completed_at: string
          created_at: string
          updated_at: string
        }
        Insert: {
          event_id: string
          handler: string
          organization_id: string
          completed_at?: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          event_id?: string
          handler?: string
          organization_id?: string
          completed_at?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "outbox_event_handlers_event_id_organization_id_fkey"
            columns: ["event_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "outbox_events"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "outbox_event_handlers_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      outbox_events: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          type: string
          schema_version: number
          entity_table: string
          entity_id: string
          payload: Json
          correlation_id: string
          status: string
          attempts: number
          next_attempt_at: string
          locked_at: string | null
          locked_by: string | null
          lock_expires_at: string | null
          last_error: string | null
          processed_at: string | null
          retried_at: string | null
          retried_by_person_id: string | null
          created_at: string
          updated_at: string
          causation_id: string | null
          causation_depth: number
          manual_retries: number
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          type: string
          schema_version?: number
          entity_table: string
          entity_id: string
          payload?: Json
          correlation_id: string
          status?: string
          attempts?: number
          next_attempt_at?: string
          locked_at?: string | null
          locked_by?: string | null
          lock_expires_at?: string | null
          last_error?: string | null
          processed_at?: string | null
          retried_at?: string | null
          retried_by_person_id?: string | null
          created_at?: string
          updated_at?: string
          causation_id?: string | null
          causation_depth?: number
          manual_retries?: number
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          type?: string
          schema_version?: number
          entity_table?: string
          entity_id?: string
          payload?: Json
          correlation_id?: string
          status?: string
          attempts?: number
          next_attempt_at?: string
          locked_at?: string | null
          locked_by?: string | null
          lock_expires_at?: string | null
          last_error?: string | null
          processed_at?: string | null
          retried_at?: string | null
          retried_by_person_id?: string | null
          created_at?: string
          updated_at?: string
          causation_id?: string | null
          causation_depth?: number
          manual_retries?: number
        }
        Relationships: [
          {
            foreignKeyName: "outbox_events_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "outbox_events_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "outbox_events_retried_by_person_id_organization_id_fkey"
            columns: ["retried_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      people: {
        Row: {
          id: string
          organization_id: string
          first_name: string
          last_name: string
          preferred_name: string | null
          email: string | null
          phone: string | null
          employee_number: string | null
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          first_name: string
          last_name: string
          preferred_name?: string | null
          email?: string | null
          phone?: string | null
          employee_number?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          first_name?: string
          last_name?: string
          preferred_name?: string | null
          email?: string | null
          phone?: string | null
          employee_number?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "people_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      person_job_titles: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          job_title_id: string
          location_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          job_title_id: string
          location_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          job_title_id?: string
          location_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "person_job_titles_job_title_id_organization_id_fkey"
            columns: ["job_title_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "job_titles"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "person_job_titles_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "person_job_titles_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "person_job_titles_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      person_qualifications: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          qualification_id: string
          valid_from: string | null
          expires_on: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          qualification_id: string
          valid_from?: string | null
          expires_on?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          qualification_id?: string
          valid_from?: string | null
          expires_on?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "person_qualifications_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "person_qualifications_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "person_qualifications_qualification_id_organization_id_fkey"
            columns: ["qualification_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "qualifications"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      platform_admins: {
        Row: {
          user_id: string
          note: string | null
          created_at: string
        }
        Insert: {
          user_id: string
          note?: string | null
          created_at?: string
        }
        Update: {
          user_id?: string
          note?: string | null
          created_at?: string
        }
        Relationships: [
        ]
      }
      position_qualifications: {
        Row: {
          id: string
          organization_id: string
          position_id: string
          qualification_id: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          position_id: string
          qualification_id: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          position_id?: string
          qualification_id?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "position_qualifications_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "position_qualifications_position_id_organization_id_fkey"
            columns: ["position_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "positions"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "position_qualifications_qualification_id_organization_id_fkey"
            columns: ["qualification_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "qualifications"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      positions: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          name: string
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          name: string
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          name?: string
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "positions_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "positions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      push_subscriptions: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          endpoint: string
          p256dh: string
          auth_secret: string
          user_agent: string | null
          last_used_at: string | null
          disabled_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          endpoint: string
          p256dh: string
          auth_secret: string
          user_agent?: string | null
          last_used_at?: string | null
          disabled_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          endpoint?: string
          p256dh?: string
          auth_secret?: string
          user_agent?: string | null
          last_used_at?: string | null
          disabled_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "push_subscriptions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "push_subscriptions_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      qualifications: {
        Row: {
          id: string
          organization_id: string
          name: string
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          name: string
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          name?: string
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "qualifications_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      reading_missed_slots: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          reading_type_id: string
          slot_at: string
          on_duty_person_ids: string[]
          event_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          reading_type_id: string
          slot_at: string
          on_duty_person_ids?: string[]
          event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          reading_type_id?: string
          slot_at?: string
          on_duty_person_ids?: string[]
          event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "reading_missed_slots_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "reading_missed_slots_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "reading_missed_slots_reading_type_id_organization_id_locat_fkey"
            columns: ["reading_type_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "reading_types"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      reading_types: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string | null
          name: string
          unit: string | null
          min_value: number | null
          max_value: number | null
          decimals: number
          schedule_kind: string
          times: string[] | null
          every_minutes: number | null
          window_start: string | null
          window_end: string | null
          days_of_week: number[] | null
          grace_minutes: number
          status: string
          starter_key: string | null
          scheduled_since: string | null
          created_by_person_id: string | null
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id?: string | null
          name: string
          unit?: string | null
          min_value?: number | null
          max_value?: number | null
          decimals?: number
          schedule_kind?: string
          times?: string[] | null
          every_minutes?: number | null
          window_start?: string | null
          window_end?: string | null
          days_of_week?: number[] | null
          grace_minutes?: number
          status?: string
          starter_key?: string | null
          scheduled_since?: string | null
          created_by_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string | null
          name?: string
          unit?: string | null
          min_value?: number | null
          max_value?: number | null
          decimals?: number
          schedule_kind?: string
          times?: string[] | null
          every_minutes?: number | null
          window_start?: string | null
          window_end?: string | null
          days_of_week?: number[] | null
          grace_minutes?: number
          status?: string
          starter_key?: string | null
          scheduled_since?: string | null
          created_by_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "reading_types_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "reading_types_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "reading_types_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "reading_types_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      readings: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          reading_type_id: string
          value: number
          unit: string | null
          min_value: number | null
          max_value: number | null
          out_of_range: boolean
          action_note: string | null
          taken_at: string
          taken_by_person_id: string
          client_submission_id: string
          corrects_reading_id: string | null
          events_capped: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          reading_type_id: string
          value: number
          unit?: string | null
          min_value?: number | null
          max_value?: number | null
          out_of_range: boolean
          action_note?: string | null
          taken_at: string
          taken_by_person_id: string
          client_submission_id: string
          corrects_reading_id?: string | null
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          reading_type_id?: string
          value?: number
          unit?: string | null
          min_value?: number | null
          max_value?: number | null
          out_of_range?: boolean
          action_note?: string | null
          taken_at?: string
          taken_by_person_id?: string
          client_submission_id?: string
          corrects_reading_id?: string | null
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "readings_corrects_reading_id_organization_id_location_id_fkey"
            columns: ["corrects_reading_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "readings"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "readings_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "readings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "readings_reading_type_id_organization_id_location_id_fkey"
            columns: ["reading_type_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "reading_types"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "readings_taken_by_person_id_organization_id_fkey"
            columns: ["taken_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      role_assignments: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          role_id: string
          location_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          role_id: string
          location_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          role_id?: string
          location_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "role_assignments_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "role_assignments_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "role_assignments_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "role_assignments_role_id_fkey"
            columns: ["role_id"]
            isOneToOne: false
            referencedRelation: "roles"
            referencedColumns: ["id"]
          },
        ]
      }
      role_default_permissions: {
        Row: {
          id: string
          organization_id: string | null
          role_id: string
          module_key: string
          level: Database["public"]["Enums"]["permission_level"]
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id?: string | null
          role_id: string
          module_key: string
          level: Database["public"]["Enums"]["permission_level"]
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string | null
          role_id?: string
          module_key?: string
          level?: Database["public"]["Enums"]["permission_level"]
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "role_default_permissions_module_key_fkey"
            columns: ["module_key"]
            isOneToOne: false
            referencedRelation: "modules"
            referencedColumns: ["key"]
          },
          {
            foreignKeyName: "role_default_permissions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "role_default_permissions_role_id_fkey"
            columns: ["role_id"]
            isOneToOne: false
            referencedRelation: "roles"
            referencedColumns: ["id"]
          },
        ]
      }
      roles: {
        Row: {
          id: string
          organization_id: string | null
          key: string
          name: string
          description: string | null
          rank: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id?: string | null
          key: string
          name: string
          description?: string | null
          rank: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string | null
          key?: string
          name?: string
          description?: string | null
          rank?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "roles_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      schedule_import_kind_rules: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          source_id: string
          match_type: string
          pattern: string
          kind: string
          priority: number
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          source_id: string
          match_type: string
          pattern: string
          kind: string
          priority?: number
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          source_id?: string
          match_type?: string
          pattern?: string
          kind?: string
          priority?: number
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "schedule_import_kind_rules_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedule_import_kind_rules_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedule_import_kind_rules_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "schedule_import_kind_rules_source_id_organization_id_location_id_fkey"
            columns: ["source_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "schedule_import_sources"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      schedule_import_place_rules: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          source_id: string
          match_type: string
          pattern: string
          space_id: string
          priority: number
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          source_id: string
          match_type: string
          pattern: string
          space_id: string
          priority?: number
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          source_id?: string
          match_type?: string
          pattern?: string
          space_id?: string
          priority?: number
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "schedule_import_place_rules_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedule_import_place_rules_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedule_import_place_rules_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "schedule_import_place_rules_source_id_organization_id_location_id_fkey"
            columns: ["source_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "schedule_import_sources"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "schedule_import_place_rules_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      schedule_import_runs: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          source_id: string
          trigger: string
          started_by_person_id: string | null
          status: string
          started_at: string
          finished_at: string | null
          events_seen: number
          inserted: number
          updated: number
          removed: number
          skipped: number
          clashes: number
          refused_removals: number | null
          unmatched_places: Json
          warnings: string[]
          error: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          source_id: string
          trigger: string
          started_by_person_id?: string | null
          status?: string
          started_at?: string
          finished_at?: string | null
          events_seen?: number
          inserted?: number
          updated?: number
          removed?: number
          skipped?: number
          clashes?: number
          refused_removals?: number | null
          unmatched_places?: Json
          warnings?: string[]
          error?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          source_id?: string
          trigger?: string
          started_by_person_id?: string | null
          status?: string
          started_at?: string
          finished_at?: string | null
          events_seen?: number
          inserted?: number
          updated?: number
          removed?: number
          skipped?: number
          clashes?: number
          refused_removals?: number | null
          unmatched_places?: Json
          warnings?: string[]
          error?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "schedule_import_runs_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedule_import_runs_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "schedule_import_runs_source_id_organization_id_location_id_fkey"
            columns: ["source_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "schedule_import_sources"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "schedule_import_runs_started_by_person_id_organization_id_fkey"
            columns: ["started_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      schedule_import_sources: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          name: string
          provider: string
          status: string
          archived_at: string | null
          default_space_id: string | null
          default_kind: string
          window_past_days: number
          window_future_days: number
          daysmart_company: string | null
          secret_masked: string | null
          secret_updated_at: string | null
          last_attempt_at: string | null
          last_synced_at: string | null
          last_status: string | null
          last_error: string | null
          consecutive_failures: number
          alerted_at: string | null
          removal_waiver_max: number | null
          removal_waiver_person_id: string | null
          removal_waiver_expires_at: string | null
          lock_run_id: string | null
          lock_expires_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
          last_refused_removals: number | null
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          name: string
          provider: string
          status?: string
          archived_at?: string | null
          default_space_id?: string | null
          default_kind?: string
          window_past_days?: number
          window_future_days?: number
          daysmart_company?: string | null
          secret_masked?: string | null
          secret_updated_at?: string | null
          last_attempt_at?: string | null
          last_synced_at?: string | null
          last_status?: string | null
          last_error?: string | null
          consecutive_failures?: number
          alerted_at?: string | null
          removal_waiver_max?: number | null
          removal_waiver_person_id?: string | null
          removal_waiver_expires_at?: string | null
          lock_run_id?: string | null
          lock_expires_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
          last_refused_removals?: number | null
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          name?: string
          provider?: string
          status?: string
          archived_at?: string | null
          default_space_id?: string | null
          default_kind?: string
          window_past_days?: number
          window_future_days?: number
          daysmart_company?: string | null
          secret_masked?: string | null
          secret_updated_at?: string | null
          last_attempt_at?: string | null
          last_synced_at?: string | null
          last_status?: string | null
          last_error?: string | null
          consecutive_failures?: number
          alerted_at?: string | null
          removal_waiver_max?: number | null
          removal_waiver_person_id?: string | null
          removal_waiver_expires_at?: string | null
          lock_run_id?: string | null
          lock_expires_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
          last_refused_removals?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "schedule_import_sources_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedule_import_sources_default_space_id_organization_id_location_id_fkey"
            columns: ["default_space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "schedule_import_sources_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedule_import_sources_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "schedule_import_sources_removal_waiver_person_id_organization_id_fkey"
            columns: ["removal_waiver_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      schedules: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          week_start: string
          status: string
          published_at: string | null
          published_by_person_id: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          week_start: string
          status?: string
          published_at?: string | null
          published_by_person_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          week_start?: string
          status?: string
          published_at?: string | null
          published_by_person_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "schedules_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedules_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "schedules_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "schedules_published_by_person_id_organization_id_fkey"
            columns: ["published_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      shift_claims: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          shift_id: string
          person_id: string
          status: string
          decided_by_person_id: string | null
          decided_at: string | null
          auto_approved: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          shift_id: string
          person_id: string
          status?: string
          decided_by_person_id?: string | null
          decided_at?: string | null
          auto_approved?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          shift_id?: string
          person_id?: string
          status?: string
          decided_by_person_id?: string | null
          decided_at?: string | null
          auto_approved?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "shift_claims_decided_by_person_id_organization_id_fkey"
            columns: ["decided_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_claims_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_claims_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "shift_claims_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_claims_shift_id_organization_id_location_id_fkey"
            columns: ["shift_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "shifts"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      shift_swaps: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          kind: string
          shift_id: string
          counter_shift_id: string | null
          from_person_id: string
          to_person_id: string | null
          note: string | null
          status: string
          accepted_at: string | null
          decided_by_person_id: string | null
          decided_at: string | null
          auto_approved: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          kind: string
          shift_id: string
          counter_shift_id?: string | null
          from_person_id: string
          to_person_id?: string | null
          note?: string | null
          status?: string
          accepted_at?: string | null
          decided_by_person_id?: string | null
          decided_at?: string | null
          auto_approved?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          kind?: string
          shift_id?: string
          counter_shift_id?: string | null
          from_person_id?: string
          to_person_id?: string | null
          note?: string | null
          status?: string
          accepted_at?: string | null
          decided_by_person_id?: string | null
          decided_at?: string | null
          auto_approved?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "shift_swaps_counter_shift_id_organization_id_location_id_fkey"
            columns: ["counter_shift_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "shifts"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "shift_swaps_decided_by_person_id_organization_id_fkey"
            columns: ["decided_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_swaps_from_person_id_organization_id_fkey"
            columns: ["from_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_swaps_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_swaps_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "shift_swaps_shift_id_organization_id_location_id_fkey"
            columns: ["shift_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "shifts"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "shift_swaps_to_person_id_organization_id_fkey"
            columns: ["to_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      shift_template_items: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          template_id: string
          position_id: string
          day_offset: number
          space_id: string | null
          start_time: string
          duration_minutes: number
          assigned_person_id: string | null
          notes: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          template_id: string
          position_id: string
          day_offset: number
          space_id?: string | null
          start_time: string
          duration_minutes: number
          assigned_person_id?: string | null
          notes?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          template_id?: string
          position_id?: string
          day_offset?: number
          space_id?: string | null
          start_time?: string
          duration_minutes?: number
          assigned_person_id?: string | null
          notes?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "shift_template_items_assigned_person_id_organization_id_fkey"
            columns: ["assigned_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_template_items_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_template_items_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "shift_template_items_position_id_organization_id_fkey"
            columns: ["position_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "positions"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_template_items_template_id_organization_id_location__fkey"
            columns: ["template_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "shift_templates"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      shift_templates: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          name: string
          span_days: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          name: string
          span_days?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          name?: string
          span_days?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "shift_templates_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shift_templates_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      shifts: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          schedule_id: string
          space_id: string | null
          position_id: string
          starts_at: string
          ends_at: string
          assigned_person_id: string | null
          status: string
          notes: string | null
          created_by_person_id: string | null
          cancelled_at: string | null
          override_kinds: string[] | null
          override_by_person_id: string | null
          override_at: string | null
          uncovered_emitted_for: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          schedule_id: string
          space_id?: string | null
          position_id: string
          starts_at: string
          ends_at: string
          assigned_person_id?: string | null
          status?: string
          notes?: string | null
          created_by_person_id?: string | null
          cancelled_at?: string | null
          override_kinds?: string[] | null
          override_by_person_id?: string | null
          override_at?: string | null
          uncovered_emitted_for?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          schedule_id?: string
          space_id?: string | null
          position_id?: string
          starts_at?: string
          ends_at?: string
          assigned_person_id?: string | null
          status?: string
          notes?: string | null
          created_by_person_id?: string | null
          cancelled_at?: string | null
          override_kinds?: string[] | null
          override_by_person_id?: string | null
          override_at?: string | null
          uncovered_emitted_for?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "shifts_assigned_person_id_organization_id_fkey"
            columns: ["assigned_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shifts_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shifts_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shifts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "shifts_override_by_person_id_organization_id_fkey"
            columns: ["override_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shifts_position_id_organization_id_fkey"
            columns: ["position_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "positions"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "shifts_schedule_id_organization_id_location_id_fkey"
            columns: ["schedule_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "schedules"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      space_closures: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string | null
          starts_at: string
          ends_at: string
          reason: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id?: string | null
          starts_at: string
          ends_at: string
          reason?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string | null
          starts_at?: string
          ends_at?: string
          reason?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "space_closures_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "space_closures_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "space_closures_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      space_hours: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string
          day_of_week: number
          opens_at: string
          closes_at: string
          effective_from: string | null
          effective_to: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id: string
          day_of_week: number
          opens_at: string
          closes_at: string
          effective_from?: string | null
          effective_to?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string
          day_of_week?: number
          opens_at?: string
          closes_at?: string
          effective_from?: string | null
          effective_to?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "space_hours_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "space_hours_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "space_hours_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      space_kinds: {
        Row: {
          id: string
          organization_id: string
          key: string
          name: string
          sort_order: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          key: string
          name: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          key?: string
          name?: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "space_kinds_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      spaces: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_kind_id: string
          parent_space_id: string | null
          name: string
          description: string | null
          capacity: number | null
          sort_order: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_kind_id: string
          parent_space_id?: string | null
          name: string
          description?: string | null
          capacity?: number | null
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_kind_id?: string
          parent_space_id?: string | null
          name?: string
          description?: string | null
          capacity?: number | null
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "spaces_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "spaces_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "spaces_parent_space_id_organization_id_location_id_fkey"
            columns: ["parent_space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "spaces_space_kind_id_organization_id_fkey"
            columns: ["space_kind_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "space_kinds"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      task_events: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          task_id: string
          kind: string
          actor_person_id: string | null
          from_status: string | null
          to_status: string | null
          assigned_person_id: string | null
          assigned_job_title_id: string | null
          body: string | null
          source_event_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          task_id: string
          kind: string
          actor_person_id?: string | null
          from_status?: string | null
          to_status?: string | null
          assigned_person_id?: string | null
          assigned_job_title_id?: string | null
          body?: string | null
          source_event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          task_id?: string
          kind?: string
          actor_person_id?: string | null
          from_status?: string | null
          to_status?: string | null
          assigned_person_id?: string | null
          assigned_job_title_id?: string | null
          body?: string | null
          source_event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "task_events_actor_person_id_organization_id_fkey"
            columns: ["actor_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "task_events_assigned_job_title_id_organization_id_fkey"
            columns: ["assigned_job_title_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "job_titles"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "task_events_assigned_person_id_organization_id_fkey"
            columns: ["assigned_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "task_events_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "task_events_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "task_events_task_id_organization_id_location_id_fkey"
            columns: ["task_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "tasks"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      task_templates: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          title: string
          instructions: string | null
          default_priority: string
          due_offset_minutes: number | null
          assign_to: string
          assign_job_title_id: string | null
          assign_person_id: string | null
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          title: string
          instructions?: string | null
          default_priority?: string
          due_offset_minutes?: number | null
          assign_to?: string
          assign_job_title_id?: string | null
          assign_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          title?: string
          instructions?: string | null
          default_priority?: string
          due_offset_minutes?: number | null
          assign_to?: string
          assign_job_title_id?: string | null
          assign_person_id?: string | null
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "task_templates_assign_job_title_id_organization_id_fkey"
            columns: ["assign_job_title_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "job_titles"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "task_templates_assign_person_id_organization_id_fkey"
            columns: ["assign_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "task_templates_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "task_templates_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      tasks: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string | null
          title: string
          instructions: string | null
          status: string
          priority: string
          due_at: string | null
          assigned_person_id: string | null
          assigned_job_title_id: string | null
          created_by_person_id: string | null
          completed_by_person_id: string | null
          completed_at: string | null
          cancelled_at: string | null
          source_event_id: string | null
          source_rule_id: string | null
          task_template_id: string | null
          overdue_emitted_for: string | null
          created_at: string
          updated_at: string
          escalated_for: string | null
          on_shift_for: string | null
          on_shift_state: string | null
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id?: string | null
          title: string
          instructions?: string | null
          status?: string
          priority?: string
          due_at?: string | null
          assigned_person_id?: string | null
          assigned_job_title_id?: string | null
          created_by_person_id?: string | null
          completed_by_person_id?: string | null
          completed_at?: string | null
          cancelled_at?: string | null
          source_event_id?: string | null
          source_rule_id?: string | null
          task_template_id?: string | null
          overdue_emitted_for?: string | null
          created_at?: string
          updated_at?: string
          escalated_for?: string | null
          on_shift_for?: string | null
          on_shift_state?: string | null
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string | null
          title?: string
          instructions?: string | null
          status?: string
          priority?: string
          due_at?: string | null
          assigned_person_id?: string | null
          assigned_job_title_id?: string | null
          created_by_person_id?: string | null
          completed_by_person_id?: string | null
          completed_at?: string | null
          cancelled_at?: string | null
          source_event_id?: string | null
          source_rule_id?: string | null
          task_template_id?: string | null
          overdue_emitted_for?: string | null
          created_at?: string
          updated_at?: string
          escalated_for?: string | null
          on_shift_for?: string | null
          on_shift_state?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "tasks_assigned_job_title_id_organization_id_fkey"
            columns: ["assigned_job_title_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "job_titles"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "tasks_assigned_person_id_organization_id_fkey"
            columns: ["assigned_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "tasks_completed_by_person_id_organization_id_fkey"
            columns: ["completed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "tasks_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "tasks_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "tasks_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "tasks_source_rule_id_organization_id_fkey"
            columns: ["source_rule_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "workflow_rules"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "tasks_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "tasks_task_template_id_organization_id_fkey"
            columns: ["task_template_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "task_templates"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      time_clock_kiosks: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          name: string
          token_hash: string
          created_by_person_id: string
          last_used_at: string | null
          failed_pins_window_start: string | null
          failed_pins_count: number
          locked_until: string | null
          revoked_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          name: string
          token_hash: string
          created_by_person_id: string
          last_used_at?: string | null
          failed_pins_window_start?: string | null
          failed_pins_count?: number
          locked_until?: string | null
          revoked_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          name?: string
          token_hash?: string
          created_by_person_id?: string
          last_used_at?: string | null
          failed_pins_window_start?: string | null
          failed_pins_count?: number
          locked_until?: string | null
          revoked_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "time_clock_kiosks_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_clock_kiosks_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_clock_kiosks_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      time_clock_location_settings: {
        Row: {
          location_id: string
          organization_id: string
          geo_mode: string
          latitude: number | null
          longitude: number | null
          radius_m: number
          phone_clock_in: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          location_id: string
          organization_id: string
          geo_mode?: string
          latitude?: number | null
          longitude?: number | null
          radius_m?: number
          phone_clock_in?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          location_id?: string
          organization_id?: string
          geo_mode?: string
          latitude?: number | null
          longitude?: number | null
          radius_m?: number
          phone_clock_in?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "time_clock_location_settings_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_clock_location_settings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      time_clock_no_shows: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          shift_id: string
          person_id: string
          shift_starts_at: string
          event_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          shift_id: string
          person_id: string
          shift_starts_at: string
          event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          shift_id?: string
          person_id?: string
          shift_starts_at?: string
          event_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "time_clock_no_shows_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_clock_no_shows_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "time_clock_no_shows_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_clock_no_shows_shift_id_organization_id_location_id_fkey"
            columns: ["shift_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "shifts"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      time_clock_pins: {
        Row: {
          organization_id: string
          person_id: string
          pin_hash: string
          failed_count: number
          locked_until: string | null
          day_failed_count: number
          day_window_start: string | null
          set_at: string
          created_at: string
          updated_at: string
        }
        Insert: {
          organization_id: string
          person_id: string
          pin_hash: string
          failed_count?: number
          locked_until?: string | null
          day_failed_count?: number
          day_window_start?: string | null
          set_at?: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          organization_id?: string
          person_id?: string
          pin_hash?: string
          failed_count?: number
          locked_until?: string | null
          day_failed_count?: number
          day_window_start?: string | null
          set_at?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "time_clock_pins_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "time_clock_pins_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: true
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      time_clock_settings: {
        Row: {
          organization_id: string
          pay_period_kind: string
          pay_period_anchor: string
          week_starts_on: number
          weekly_overtime_minutes: number | null
          created_at: string
          updated_at: string
        }
        Insert: {
          organization_id: string
          pay_period_kind?: string
          pay_period_anchor?: string
          week_starts_on?: number
          weekly_overtime_minutes?: number | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          organization_id?: string
          pay_period_kind?: string
          pay_period_anchor?: string
          week_starts_on?: number
          weekly_overtime_minutes?: number | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "time_clock_settings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: true
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      time_off_requests: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          starts_on: string
          ends_on: string
          reason: string | null
          status: string
          decided_by_person_id: string | null
          decided_at: string | null
          cancelled_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          starts_on: string
          ends_on: string
          reason?: string | null
          status?: string
          decided_by_person_id?: string | null
          decided_at?: string | null
          cancelled_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          starts_on?: string
          ends_on?: string
          reason?: string | null
          status?: string
          decided_by_person_id?: string | null
          decided_at?: string | null
          cancelled_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "time_off_requests_decided_by_person_id_organization_id_fkey"
            columns: ["decided_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_off_requests_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "time_off_requests_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      time_punch_edits: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          punch_id: string
          old_clock_in_at: string | null
          old_clock_out_at: string | null
          old_break_minutes: number | null
          new_clock_in_at: string
          new_clock_out_at: string | null
          new_break_minutes: number
          reason: string
          edited_by_person_id: string
          edited_at: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          punch_id: string
          old_clock_in_at?: string | null
          old_clock_out_at?: string | null
          old_break_minutes?: number | null
          new_clock_in_at: string
          new_clock_out_at?: string | null
          new_break_minutes: number
          reason: string
          edited_by_person_id: string
          edited_at?: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          punch_id?: string
          old_clock_in_at?: string | null
          old_clock_out_at?: string | null
          old_break_minutes?: number | null
          new_clock_in_at?: string
          new_clock_out_at?: string | null
          new_break_minutes?: number
          reason?: string
          edited_by_person_id?: string
          edited_at?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "time_punch_edits_edited_by_person_id_organization_id_fkey"
            columns: ["edited_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_punch_edits_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_punch_edits_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "time_punch_edits_punch_id_organization_id_location_id_fkey"
            columns: ["punch_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "time_punches"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      time_punches: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          person_id: string
          shift_id: string | null
          clock_in_at: string
          clock_out_at: string | null
          break_minutes: number
          source: string
          client_submission_id: string | null
          clock_out_submission_id: string | null
          created_by_person_id: string | null
          missed_clock_out_flagged_at: string | null
          missed_clock_out_event_id: string | null
          created_at: string
          updated_at: string
          kiosk_id: string | null
          clock_out_kiosk_id: string | null
          clock_in_geo: string
          clock_out_geo: string | null
          clock_in_distance_m: number | null
          clock_in_accuracy_m: number | null
          clock_out_distance_m: number | null
          clock_out_accuracy_m: number | null
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          person_id: string
          shift_id?: string | null
          clock_in_at: string
          clock_out_at?: string | null
          break_minutes?: number
          source: string
          client_submission_id?: string | null
          clock_out_submission_id?: string | null
          created_by_person_id?: string | null
          missed_clock_out_flagged_at?: string | null
          missed_clock_out_event_id?: string | null
          created_at?: string
          updated_at?: string
          kiosk_id?: string | null
          clock_out_kiosk_id?: string | null
          clock_in_geo?: string
          clock_out_geo?: string | null
          clock_in_distance_m?: number | null
          clock_in_accuracy_m?: number | null
          clock_out_distance_m?: number | null
          clock_out_accuracy_m?: number | null
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          person_id?: string
          shift_id?: string | null
          clock_in_at?: string
          clock_out_at?: string | null
          break_minutes?: number
          source?: string
          client_submission_id?: string | null
          clock_out_submission_id?: string | null
          created_by_person_id?: string | null
          missed_clock_out_flagged_at?: string | null
          missed_clock_out_event_id?: string | null
          created_at?: string
          updated_at?: string
          kiosk_id?: string | null
          clock_out_kiosk_id?: string | null
          clock_in_geo?: string
          clock_out_geo?: string | null
          clock_in_distance_m?: number | null
          clock_in_accuracy_m?: number | null
          clock_out_distance_m?: number | null
          clock_out_accuracy_m?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "time_punches_clock_out_kiosk_id_organization_id_location_i_fkey"
            columns: ["clock_out_kiosk_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "time_clock_kiosks"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "time_punches_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_punches_kiosk_id_organization_id_location_id_fkey"
            columns: ["kiosk_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "time_clock_kiosks"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "time_punches_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_punches_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "time_punches_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "time_punches_shift_id_organization_id_location_id_fkey"
            columns: ["shift_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "shifts"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      timesheet_events: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          timesheet_id: string
          kind: string
          reason: string | null
          actor_person_id: string
          at: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          timesheet_id: string
          kind: string
          reason?: string | null
          actor_person_id: string
          at?: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          timesheet_id?: string
          kind?: string
          reason?: string | null
          actor_person_id?: string
          at?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "timesheet_events_actor_person_id_organization_id_fkey"
            columns: ["actor_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "timesheet_events_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "timesheet_events_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "timesheet_events_timesheet_id_organization_id_location_id_fkey"
            columns: ["timesheet_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "timesheets"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      timesheets: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          person_id: string
          period_start: string
          period_end: string
          status: string
          confirmed_at: string | null
          approved_at: string | null
          approved_by_person_id: string | null
          worked_minutes: number | null
          break_minutes: number | null
          regular_minutes: number | null
          overtime_minutes: number | null
          punch_count: number | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          person_id: string
          period_start: string
          period_end: string
          status?: string
          confirmed_at?: string | null
          approved_at?: string | null
          approved_by_person_id?: string | null
          worked_minutes?: number | null
          break_minutes?: number | null
          regular_minutes?: number | null
          overtime_minutes?: number | null
          punch_count?: number | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          person_id?: string
          period_start?: string
          period_end?: string
          status?: string
          confirmed_at?: string | null
          approved_at?: string | null
          approved_by_person_id?: string | null
          worked_minutes?: number | null
          break_minutes?: number | null
          regular_minutes?: number | null
          overtime_minutes?: number | null
          punch_count?: number | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "timesheets_approved_by_person_id_organization_id_fkey"
            columns: ["approved_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "timesheets_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "timesheets_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "timesheets_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      user_permissions: {
        Row: {
          id: string
          organization_id: string
          person_id: string
          location_id: string | null
          module_key: string
          level: Database["public"]["Enums"]["permission_level"]
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          person_id: string
          location_id?: string | null
          module_key: string
          level: Database["public"]["Enums"]["permission_level"]
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          person_id?: string
          location_id?: string | null
          module_key?: string
          level?: Database["public"]["Enums"]["permission_level"]
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "user_permissions_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "user_permissions_module_key_fkey"
            columns: ["module_key"]
            isOneToOne: false
            referencedRelation: "modules"
            referencedColumns: ["key"]
          },
          {
            foreignKeyName: "user_permissions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "user_permissions_person_id_organization_id_fkey"
            columns: ["person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      work_order_updates: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          work_order_id: string
          kind: string
          author_person_id: string | null
          note: string | null
          from_status: string | null
          to_status: string | null
          parts_used: string | null
          assigned_person_id: string | null
          client_submission_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          work_order_id: string
          kind: string
          author_person_id?: string | null
          note?: string | null
          from_status?: string | null
          to_status?: string | null
          parts_used?: string | null
          assigned_person_id?: string | null
          client_submission_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          work_order_id?: string
          kind?: string
          author_person_id?: string | null
          note?: string | null
          from_status?: string | null
          to_status?: string | null
          parts_used?: string | null
          assigned_person_id?: string | null
          client_submission_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "work_order_updates_assigned_person_id_organization_id_fkey"
            columns: ["assigned_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_order_updates_author_person_id_organization_id_fkey"
            columns: ["author_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_order_updates_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_order_updates_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "work_order_updates_work_order_id_organization_id_location__fkey"
            columns: ["work_order_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "work_orders"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      work_orders: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          asset_id: string | null
          space_id: string | null
          source: string
          source_request_id: string | null
          source_rink_alert_id: string | null
          source_checklist_run_id: string | null
          source_item_key: string | null
          maintenance_plan_id: string | null
          plan_due_on: string | null
          title: string
          description: string | null
          priority: string
          due_on: string | null
          assigned_person_id: string | null
          status: string
          completed_at: string | null
          completed_by_person_id: string | null
          cancelled_at: string | null
          cancelled_by_person_id: string | null
          completed_event_id: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          asset_id?: string | null
          space_id?: string | null
          source: string
          source_request_id?: string | null
          source_rink_alert_id?: string | null
          source_checklist_run_id?: string | null
          source_item_key?: string | null
          maintenance_plan_id?: string | null
          plan_due_on?: string | null
          title: string
          description?: string | null
          priority?: string
          due_on?: string | null
          assigned_person_id?: string | null
          status?: string
          completed_at?: string | null
          completed_by_person_id?: string | null
          cancelled_at?: string | null
          cancelled_by_person_id?: string | null
          completed_event_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          asset_id?: string | null
          space_id?: string | null
          source?: string
          source_request_id?: string | null
          source_rink_alert_id?: string | null
          source_checklist_run_id?: string | null
          source_item_key?: string | null
          maintenance_plan_id?: string | null
          plan_due_on?: string | null
          title?: string
          description?: string | null
          priority?: string
          due_on?: string | null
          assigned_person_id?: string | null
          status?: string
          completed_at?: string | null
          completed_by_person_id?: string | null
          cancelled_at?: string | null
          cancelled_by_person_id?: string | null
          completed_event_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "work_orders_asset_id_organization_id_location_id_fkey"
            columns: ["asset_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "assets"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "work_orders_assigned_person_id_organization_id_fkey"
            columns: ["assigned_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_orders_cancelled_by_person_id_organization_id_fkey"
            columns: ["cancelled_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_orders_completed_by_person_id_organization_id_fkey"
            columns: ["completed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_orders_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_orders_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_orders_maintenance_plan_id_organization_id_location_i_fkey"
            columns: ["maintenance_plan_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "maintenance_plans"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "work_orders_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "work_orders_source_checklist_run_id_organization_id_locati_fkey"
            columns: ["source_checklist_run_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "checklist_runs"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "work_orders_source_request_id_organization_id_location_id_fkey"
            columns: ["source_request_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "maintenance_requests"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "work_orders_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      workflow_rules: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          name: string
          event_type: string
          condition: Json
          task_template_id: string
          enabled: boolean
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          name: string
          event_type: string
          condition?: Json
          task_template_id: string
          enabled?: boolean
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          name?: string
          event_type?: string
          condition?: Json
          task_template_id?: string
          enabled?: boolean
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "workflow_rules_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "workflow_rules_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workflow_rules_task_template_id_organization_id_fkey"
            columns: ["task_template_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "task_templates"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      incident_photos: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          incident_id: string
          incident_kind: string
          storage_path: string
          uploaded_by_person_id: string
          client_submission_id: string
          status: string
          byte_size: number | null
          object_etag: string | null
          ready_at: string | null
          removed_at: string | null
          removed_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          incident_id: string
          incident_kind: string
          storage_path: string
          uploaded_by_person_id: string
          client_submission_id: string
          status?: string
          byte_size?: number | null
          object_etag?: string | null
          ready_at?: string | null
          removed_at?: string | null
          removed_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          incident_id?: string
          incident_kind?: string
          storage_path?: string
          uploaded_by_person_id?: string
          client_submission_id?: string
          status?: string
          byte_size?: number | null
          object_etag?: string | null
          ready_at?: string | null
          removed_at?: string | null
          removed_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "incident_photos_incident_id_organization_id_location_id_in_fkey"
            columns: ["incident_id", "organization_id", "location_id", "incident_kind"]
            isOneToOne: false
            referencedRelation: "incidents"
            referencedColumns: ["id", "organization_id", "location_id", "kind"]
          },
          {
            foreignKeyName: "incident_photos_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "incident_photos_removed_by_person_id_organization_id_fkey"
            columns: ["removed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "incident_photos_uploaded_by_person_id_organization_id_fkey"
            columns: ["uploaded_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      work_order_photos: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          work_order_id: string
          storage_path: string
          uploaded_by_person_id: string
          client_submission_id: string
          status: string
          byte_size: number | null
          object_etag: string | null
          ready_at: string | null
          removed_at: string | null
          removed_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          work_order_id: string
          storage_path: string
          uploaded_by_person_id: string
          client_submission_id: string
          status?: string
          byte_size?: number | null
          object_etag?: string | null
          ready_at?: string | null
          removed_at?: string | null
          removed_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          work_order_id?: string
          storage_path?: string
          uploaded_by_person_id?: string
          client_submission_id?: string
          status?: string
          byte_size?: number | null
          object_etag?: string | null
          ready_at?: string | null
          removed_at?: string | null
          removed_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "work_order_photos_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "work_order_photos_removed_by_person_id_organization_id_fkey"
            columns: ["removed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_order_photos_uploaded_by_person_id_organization_id_fkey"
            columns: ["uploaded_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "work_order_photos_work_order_id_organization_id_location_i_fkey"
            columns: ["work_order_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "work_orders"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      billing_settings: {
        Row: {
          id: string
          organization_id: string
          invoice_prefix: string
          payment_terms_days: number
          tax_rate_bp: number
          tax_label: string | null
          remit_to: string | null
          footer_note: string | null
          updated_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          invoice_prefix?: string
          payment_terms_days?: number
          tax_rate_bp?: number
          tax_label?: string | null
          remit_to?: string | null
          footer_note?: string | null
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          invoice_prefix?: string
          payment_terms_days?: number
          tax_rate_bp?: number
          tax_label?: string | null
          remit_to?: string | null
          footer_note?: string | null
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "billing_settings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: true
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "billing_settings_updated_by_person_id_organization_id_fkey"
            columns: ["updated_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      customers: {
        Row: {
          id: string
          organization_id: string
          name: string
          contact_name: string | null
          email: string | null
          phone: string | null
          billing_address: string | null
          notes: string | null
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          name: string
          contact_name?: string | null
          email?: string | null
          phone?: string | null
          billing_address?: string | null
          notes?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          name?: string
          contact_name?: string | null
          email?: string | null
          phone?: string | null
          billing_address?: string | null
          notes?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "customers_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "customers_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      rate_cards: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          name: string
          space_id: string | null
          booking_kind: string | null
          hourly_cents: number
          prime_days: number[] | null
          prime_start: string | null
          prime_end: string | null
          prime_hourly_cents: number | null
          flat_cents: number
          active_from: string | null
          active_to: string | null
          archived_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          name: string
          space_id?: string | null
          booking_kind?: string | null
          hourly_cents: number
          prime_days?: number[] | null
          prime_start?: string | null
          prime_end?: string | null
          prime_hourly_cents?: number | null
          flat_cents?: number
          active_from?: string | null
          active_to?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          name?: string
          space_id?: string | null
          booking_kind?: string | null
          hourly_cents?: number
          prime_days?: number[] | null
          prime_start?: string | null
          prime_end?: string | null
          prime_hourly_cents?: number | null
          flat_cents?: number
          active_from?: string | null
          active_to?: string | null
          archived_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "rate_cards_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "rate_cards_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "rate_cards_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "rate_cards_space_id_organization_id_location_id_fkey"
            columns: ["space_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "spaces"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      season_contracts: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          customer_id: string
          name: string
          starts_on: string
          ends_on: string
          hourly_cents: number
          bill_day: number
          status: string
          last_invoiced_month: string | null
          activated_at: string | null
          cancelled_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          customer_id: string
          name: string
          starts_on: string
          ends_on: string
          hourly_cents: number
          bill_day: number
          status?: string
          last_invoiced_month?: string | null
          activated_at?: string | null
          cancelled_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          customer_id?: string
          name?: string
          starts_on?: string
          ends_on?: string
          hourly_cents?: number
          bill_day?: number
          status?: string
          last_invoiced_month?: string | null
          activated_at?: string | null
          cancelled_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "season_contracts_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "season_contracts_customer_id_organization_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "season_contracts_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "season_contracts_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      booking_charges: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          booking_id: string
          customer_id: string
          contract_id: string | null
          rate_card_id: string | null
          amount_cents: number | null
          price_source: string | null
          priced_at: string | null
          contract_drafted_at: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          booking_id: string
          customer_id: string
          contract_id?: string | null
          rate_card_id?: string | null
          amount_cents?: number | null
          price_source?: string | null
          priced_at?: string | null
          contract_drafted_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          booking_id?: string
          customer_id?: string
          contract_id?: string | null
          rate_card_id?: string | null
          amount_cents?: number | null
          price_source?: string | null
          priced_at?: string | null
          contract_drafted_at?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "booking_charges_booking_id_organization_id_location_id_fkey"
            columns: ["booking_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "bookings"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "booking_charges_contract_id_organization_id_location_id_cu_fkey"
            columns: ["contract_id", "organization_id", "location_id", "customer_id"]
            isOneToOne: false
            referencedRelation: "season_contracts"
            referencedColumns: ["id", "organization_id", "location_id", "customer_id"]
          },
          {
            foreignKeyName: "booking_charges_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_charges_customer_id_organization_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_charges_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_charges_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "booking_charges_rate_card_id_organization_id_location_id_fkey"
            columns: ["rate_card_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "rate_cards"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      booking_series_customers: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          series_id: string
          customer_id: string
          contract_id: string | null
          created_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          series_id: string
          customer_id: string
          contract_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          series_id?: string
          customer_id?: string
          contract_id?: string | null
          created_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "booking_series_customers_contract_id_organization_id_locat_fkey"
            columns: ["contract_id", "organization_id", "location_id", "customer_id"]
            isOneToOne: false
            referencedRelation: "season_contracts"
            referencedColumns: ["id", "organization_id", "location_id", "customer_id"]
          },
          {
            foreignKeyName: "booking_series_customers_created_by_person_id_organization_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_series_customers_customer_id_organization_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_series_customers_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "booking_series_customers_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "booking_series_customers_series_id_organization_id_locatio_fkey"
            columns: ["series_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "booking_series"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      invoices: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          customer_id: string
          contract_id: string | null
          period_month: string | null
          number: string | null
          status: string
          issued_on: string | null
          due_on: string | null
          tax_rate_bp: number
          subtotal_cents: number
          tax_cents: number
          total_cents: number
          amount_paid_cents: number
          balance_cents: number
          out_of_sync: boolean
          notes: string | null
          voided_at: string | null
          void_reason: string | null
          voided_by_person_id: string | null
          issued_by_person_id: string | null
          created_by_person_id: string | null
          client_submission_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          customer_id: string
          contract_id?: string | null
          period_month?: string | null
          number?: string | null
          status?: string
          issued_on?: string | null
          due_on?: string | null
          tax_rate_bp?: number
          subtotal_cents?: number
          tax_cents?: number
          total_cents?: number
          amount_paid_cents?: number
          balance_cents?: number
          out_of_sync?: boolean
          notes?: string | null
          voided_at?: string | null
          void_reason?: string | null
          voided_by_person_id?: string | null
          issued_by_person_id?: string | null
          created_by_person_id?: string | null
          client_submission_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          customer_id?: string
          contract_id?: string | null
          period_month?: string | null
          number?: string | null
          status?: string
          issued_on?: string | null
          due_on?: string | null
          tax_rate_bp?: number
          subtotal_cents?: number
          tax_cents?: number
          total_cents?: number
          amount_paid_cents?: number
          balance_cents?: number
          out_of_sync?: boolean
          notes?: string | null
          voided_at?: string | null
          void_reason?: string | null
          voided_by_person_id?: string | null
          issued_by_person_id?: string | null
          created_by_person_id?: string | null
          client_submission_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "invoices_contract_id_organization_id_location_id_customer__fkey"
            columns: ["contract_id", "organization_id", "location_id", "customer_id"]
            isOneToOne: false
            referencedRelation: "season_contracts"
            referencedColumns: ["id", "organization_id", "location_id", "customer_id"]
          },
          {
            foreignKeyName: "invoices_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "invoices_customer_id_organization_id_fkey"
            columns: ["customer_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "invoices_issued_by_person_id_organization_id_fkey"
            columns: ["issued_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "invoices_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "invoices_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoices_voided_by_person_id_organization_id_fkey"
            columns: ["voided_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      invoice_lines: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          invoice_id: string
          line_type: string
          booking_id: string | null
          description: string
          quantity_milli: number
          unit_cents: number
          amount_cents: number
          live: boolean
          sort_order: number
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          invoice_id: string
          line_type: string
          booking_id?: string | null
          description: string
          quantity_milli: number
          unit_cents: number
          amount_cents: number
          live?: boolean
          sort_order?: number
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          invoice_id?: string
          line_type?: string
          booking_id?: string | null
          description?: string
          quantity_milli?: number
          unit_cents?: number
          amount_cents?: number
          live?: boolean
          sort_order?: number
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "invoice_lines_booking_id_organization_id_location_id_fkey"
            columns: ["booking_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "bookings"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "invoice_lines_invoice_id_organization_id_location_id_fkey"
            columns: ["invoice_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "invoices"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "invoice_lines_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "invoice_lines_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      payments: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          invoice_id: string
          amount_cents: number
          paid_on: string
          method: string
          reference: string | null
          reverses_payment_id: string | null
          reversal_reason: string | null
          client_payment_key: string | null
          recorded_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          invoice_id: string
          amount_cents: number
          paid_on: string
          method: string
          reference?: string | null
          reverses_payment_id?: string | null
          reversal_reason?: string | null
          client_payment_key?: string | null
          recorded_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          invoice_id?: string
          amount_cents?: number
          paid_on?: string
          method?: string
          reference?: string | null
          reverses_payment_id?: string | null
          reversal_reason?: string | null
          client_payment_key?: string | null
          recorded_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "payments_invoice_id_organization_id_location_id_fkey"
            columns: ["invoice_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "invoices"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
          {
            foreignKeyName: "payments_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "payments_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "payments_recorded_by_person_id_organization_id_fkey"
            columns: ["recorded_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "payments_reverses_payment_id_organization_id_location_id_fkey"
            columns: ["reverses_payment_id", "organization_id", "location_id"]
            isOneToOne: false
            referencedRelation: "payments"
            referencedColumns: ["id", "organization_id", "location_id"]
          },
        ]
      }
      billing_job_runs: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          run_on: string
          status: string
          contracts_seen: number
          drafted_count: number
          failed_count: number
          note: string | null
          started_at: string
          finished_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          run_on: string
          status: string
          contracts_seen?: number
          drafted_count?: number
          failed_count?: number
          note?: string | null
          started_at?: string
          finished_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          run_on?: string
          status?: string
          contracts_seen?: number
          drafted_count?: number
          failed_count?: number
          note?: string | null
          started_at?: string
          finished_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "billing_job_runs_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "billing_job_runs_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      retention_settings: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          record_type: string
          keep_days: number
          auto_purge: boolean
          updated_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          record_type: string
          keep_days: number
          auto_purge?: boolean
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          record_type?: string
          keep_days?: number
          auto_purge?: boolean
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "retention_settings_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "retention_settings_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "retention_settings_updated_by_person_id_organization_id_fkey"
            columns: ["updated_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      legal_holds: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          scope: string
          record_type: string | null
          record_id: string | null
          from_date: string | null
          until_date: string | null
          covers_from: string | null
          covers_until: string | null
          reason: string
          placed_by_person_id: string
          placed_at: string
          placed_scope: string
          released_by_person_id: string | null
          released_at: string | null
          release_reason: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          scope: string
          record_type?: string | null
          record_id?: string | null
          from_date?: string | null
          until_date?: string | null
          covers_from?: string | null
          covers_until?: string | null
          reason: string
          placed_by_person_id: string
          placed_at?: string
          placed_scope?: string
          released_by_person_id?: string | null
          released_at?: string | null
          release_reason?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          scope?: string
          record_type?: string | null
          record_id?: string | null
          from_date?: string | null
          until_date?: string | null
          covers_from?: string | null
          covers_until?: string | null
          reason?: string
          placed_by_person_id?: string
          placed_at?: string
          placed_scope?: string
          released_by_person_id?: string | null
          released_at?: string | null
          release_reason?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "legal_holds_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "legal_holds_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "legal_holds_placed_by_person_id_organization_id_fkey"
            columns: ["placed_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "legal_holds_released_by_person_id_organization_id_fkey"
            columns: ["released_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      audit_destructions: {
        Row: {
          id: string
          organization_id: string
          status: string
          covers_from: string
          covers_until: string
          row_count: number
          archive_ids: string[]
          requested_at: string
          first_approved_by_person_id: string | null
          first_approved_at: string | null
          second_approved_by_person_id: string | null
          second_approved_at: string | null
          cancelled_by_person_id: string | null
          cancelled_at: string | null
          destroyed_at: string | null
          destroyed_count: number | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          status?: string
          covers_from: string
          covers_until: string
          row_count: number
          archive_ids: string[]
          requested_at?: string
          first_approved_by_person_id?: string | null
          first_approved_at?: string | null
          second_approved_by_person_id?: string | null
          second_approved_at?: string | null
          cancelled_by_person_id?: string | null
          cancelled_at?: string | null
          destroyed_at?: string | null
          destroyed_count?: number | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          status?: string
          covers_from?: string
          covers_until?: string
          row_count?: number
          archive_ids?: string[]
          requested_at?: string
          first_approved_by_person_id?: string | null
          first_approved_at?: string | null
          second_approved_by_person_id?: string | null
          second_approved_at?: string | null
          cancelled_by_person_id?: string | null
          cancelled_at?: string | null
          destroyed_at?: string | null
          destroyed_count?: number | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "audit_destructions_cancelled_by_person_id_organization_id_fkey"
            columns: ["cancelled_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "audit_destructions_first_approved_by_person_id_organization_id_fkey"
            columns: ["first_approved_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "audit_destructions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "audit_destructions_second_approved_by_person_id_organization_id_fkey"
            columns: ["second_approved_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      document_categories: {
        Row: {
          id: string
          organization_id: string
          key: string
          label: string
          sort_order: number
          archived_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          key: string
          label: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          key?: string
          label?: string
          sort_order?: number
          archived_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "document_categories_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      documents: {
        Row: {
          id: string
          organization_id: string
          location_id: string | null
          category_id: string
          title: string
          description: string | null
          audience: string
          expires_on: string | null
          current_version_no: number
          created_by_person_id: string
          client_submission_id: string
          archived_at: string | null
          archived_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id?: string | null
          category_id: string
          title: string
          description?: string | null
          audience?: string
          expires_on?: string | null
          current_version_no?: number
          created_by_person_id: string
          client_submission_id: string
          archived_at?: string | null
          archived_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string | null
          category_id?: string
          title?: string
          description?: string | null
          audience?: string
          expires_on?: string | null
          current_version_no?: number
          created_by_person_id?: string
          client_submission_id?: string
          archived_at?: string | null
          archived_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "documents_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "documents_location_id_organization_id_fkey"
            columns: ["location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "documents_category_id_organization_id_fkey"
            columns: ["category_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "document_categories"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "documents_created_by_person_id_organization_id_fkey"
            columns: ["created_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "documents_archived_by_person_id_organization_id_fkey"
            columns: ["archived_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      document_versions: {
        Row: {
          id: string
          organization_id: string
          document_id: string
          version_no: number | null
          storage_path: string
          file_name: string
          mime_type: string
          byte_size: number
          object_etag: string | null
          status: string
          uploaded_by_person_id: string
          client_submission_id: string
          ready_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          document_id: string
          version_no?: number | null
          storage_path: string
          file_name: string
          mime_type: string
          byte_size: number
          object_etag?: string | null
          status?: string
          uploaded_by_person_id: string
          client_submission_id: string
          ready_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          document_id?: string
          version_no?: number | null
          storage_path?: string
          file_name?: string
          mime_type?: string
          byte_size?: number
          object_etag?: string | null
          status?: string
          uploaded_by_person_id?: string
          client_submission_id?: string
          ready_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "document_versions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "document_versions_document_id_organization_id_fkey"
            columns: ["document_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "documents"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "document_versions_uploaded_by_person_id_organization_id_fkey"
            columns: ["uploaded_by_person_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "people"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      period_report_recipients: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          person_id: string
          period: string
          enabled: boolean
          updated_by_person_id: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          person_id: string
          period: string
          enabled: boolean
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          person_id?: string
          period?: string
          enabled?: boolean
          updated_by_person_id?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: []
      }
      period_report_runs: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          period: string
          start_date: string
          end_date: string
          event_id: string | null
          recipient_count: number | null
          sent_at: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          period: string
          start_date: string
          end_date: string
          event_id?: string | null
          recipient_count?: number | null
          sent_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          period?: string
          start_date?: string
          end_date?: string
          event_id?: string | null
          recipient_count?: number | null
          sent_at?: string | null
          created_at?: string
          updated_at?: string
        }
        Relationships: []
      }
      // BEGIN PHASE 8 REQUESTS (20261225000200, hand-written). authenticated cannot select
      // booking_requests.contact_name / contact_note: never select * there.
      booking_requests: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string
          title: string
          kind: string
          start_at: string
          end_at: string
          contact_name: string | null
          contact_note: string | null
          status: string
          requested_by_person_id: string
          client_submission_id: string
          booking_id: string | null
          decided_by_person_id: string | null
          decided_at: string | null
          decline_reason: string | null
          withdrawn_at: string | null
          events_capped: boolean
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id: string
          title: string
          kind: string
          start_at: string
          end_at: string
          contact_name?: string | null
          contact_note?: string | null
          status?: string
          requested_by_person_id: string
          client_submission_id: string
          booking_id?: string | null
          decided_by_person_id?: string | null
          decided_at?: string | null
          decline_reason?: string | null
          withdrawn_at?: string | null
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string
          title?: string
          kind?: string
          start_at?: string
          end_at?: string
          contact_name?: string | null
          contact_note?: string | null
          status?: string
          requested_by_person_id?: string
          client_submission_id?: string
          booking_id?: string | null
          decided_by_person_id?: string | null
          decided_at?: string | null
          decline_reason?: string | null
          withdrawn_at?: string | null
          events_capped?: boolean
          created_at?: string
          updated_at?: string
        }
        Relationships: []
      }
      booking_waitlist_entries: {
        Row: {
          id: string
          organization_id: string
          location_id: string
          space_id: string
          person_id: string
          window_start: string
          window_end: string
          status: string
          left_at: string | null
          client_submission_id: string
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          organization_id: string
          location_id: string
          space_id: string
          person_id: string
          window_start: string
          window_end: string
          status?: string
          left_at?: string | null
          client_submission_id: string
          created_at?: string
          updated_at?: string
        }
        Update: {
          id?: string
          organization_id?: string
          location_id?: string
          space_id?: string
          person_id?: string
          window_start?: string
          window_end?: string
          status?: string
          left_at?: string | null
          client_submission_id?: string
          created_at?: string
          updated_at?: string
        }
        Relationships: []
      }
      // END PHASE 8 REQUESTS
    }
    Views: {
      [_ in never]: never
    }
    Functions: {
      begin_incident_photo: {
        Args: { p_incident_id: string; p_client_submission_id: string }
        Returns: { photo_id: string; storage_path: string }[]
      }
      finish_incident_photo: {
        Args: { p_photo_id: string }
        Returns: undefined
      }
      open_incident_photo: {
        Args: { p_photo_id: string }
        Returns: string
      }
      remove_incident_photo: {
        Args: { p_photo_id: string }
        Returns: string
      }
      record_incident_export: {
        Args: { p_incident_id: string }
        Returns: undefined
      }
      begin_work_order_photo: {
        Args: { p_work_order_id: string; p_client_submission_id: string }
        Returns: { photo_id: string; storage_path: string }[]
      }
      finish_work_order_photo: {
        Args: { p_photo_id: string }
        Returns: undefined
      }
      open_work_order_photo: {
        Args: { p_photo_id: string }
        Returns: string
      }
      remove_work_order_photo: {
        Args: { p_photo_id: string }
        Returns: string
      }
      is_platform_admin: {
        Args: never
        Returns: boolean
      }
      auth_org_ids: {
        Args: never
        Returns: string[]
      }
      auth_location_ids: {
        Args: never
        Returns: string[]
      }
      current_person_id: {
        Args: { p_organization_id: string }
        Returns: string | null
      }
      has_role: {
        Args: { p_organization_id: string; p_location_id: string | null; p_role_key: string }
        Returns: boolean
      }
      actor_rank: {
        Args: { p_organization_id: string; p_location_id: string | null }
        Returns: number
      }
      effective_permission: {
        Args: { p_organization_id: string; p_location_id: string | null; p_module_key: string }
        Returns: Database["public"]["Enums"]["permission_level"]
      }
      give_on_shift_tasks: {
        Args: { p_limit?: number }
        Returns: number
      }
      has_permission: {
        Args: { p_organization_id: string; p_location_id: string | null; p_module_key: string; p_min_level: Database["public"]["Enums"]["permission_level"] }
        Returns: boolean
      }
      create_person_with_assignment: {
        Args: { p_organization_id: string; p_first_name: string; p_last_name: string; p_role_id: string; p_location_id: string | null; p_preferred_name?: string | null; p_email?: string | null; p_phone?: string | null; p_employee_number?: string | null }
        Returns: string
      }
      update_own_profile: {
        Args: { p_organization_id: string; p_preferred_name: string | null; p_phone: string | null }
        Returns: string
      }
      person_effective_permission: {
        Args: { p_organization_id: string; p_person_id: string; p_location_id: string | null; p_module_key: string }
        Returns: Database["public"]["Enums"]["permission_level"]
      }
      replace_role_assignment: {
        Args: { p_assignment_id: string; p_role_id: string; p_location_id: string | null }
        Returns: string
      }
      session_needs_mfa: {
        Args: never
        Returns: boolean
      }
      consume_rate_limit: {
        Args: { p_bucket: string; p_key: string; p_max: number; p_window_seconds: number }
        Returns: boolean
      }
      can_manage_person_account: {
        Args: { p_organization_id: string; p_person_id: string }
        Returns: boolean
      }
      claim_outbox_events: {
        Args: { p_worker: string; p_limit: number; p_lock_seconds: number }
        Returns: Database["public"]["Tables"]["outbox_events"]["Row"][]
      }
      complete_outbox_event: {
        Args: { p_id: string; p_worker: string }
        Returns: boolean
      }
      fail_outbox_event: {
        Args: { p_id: string; p_worker: string; p_error: string }
        Returns: string | null
      }
      record_outbox_handler: {
        Args: { p_event_id: string; p_handler: string }
        Returns: boolean
      }
      outbox_handlers_done: {
        Args: { p_event_id: string }
        Returns: string[]
      }
      retry_dead_outbox_event: {
        Args: { p_id: string }
        Returns: undefined
      }
      create_task: {
        Args: { p_organization_id: string; p_location_id: string; p_title: string; p_instructions?: string | null; p_due_at?: string | null; p_priority?: string; p_space_id?: string | null; p_assigned_person_id?: string | null; p_assigned_job_title_id?: string | null }
        Returns: string
      }
      start_task: {
        Args: { p_task_id: string }
        Returns: undefined
      }
      complete_task: {
        Args: { p_task_id: string; p_note?: string | null }
        Returns: undefined
      }
      reopen_task: {
        Args: { p_task_id: string; p_reason?: string | null }
        Returns: undefined
      }
      assign_task: {
        Args: { p_task_id: string; p_person_id: string | null; p_job_title_id: string | null }
        Returns: undefined
      }
      cancel_task: {
        Args: { p_task_id: string; p_reason?: string | null }
        Returns: undefined
      }
      add_task_comment: {
        Args: { p_task_id: string; p_body: string }
        Returns: string
      }
      match_workflow_rules: {
        Args: { p_event_id: string }
        Returns: { rule_id: string; task_template_id: string }[]
      }
      create_task_from_event: {
        Args: { p_event_id: string; p_rule_id: string }
        Returns: string | null
      }
      emit_overdue_task_events: {
        Args: { p_limit?: number }
        Returns: number
      }
      publish_notice: {
        Args: { p_notice_id: string; p_publish_at?: string | null }
        Returns: undefined
      }
      archive_notice: {
        Args: { p_notice_id: string }
        Returns: undefined
      }
      acknowledge_notice: {
        Args: { p_notice_id: string }
        Returns: string
      }
      send_message: {
        Args: { p_organization_id: string; p_recipient_person_ids: string[]; p_body: string }
        Returns: string
      }
      mark_message_read: {
        Args: { p_message_id: string }
        Returns: undefined
      }
      create_notification: {
        Args: { p_event_id: string; p_person_id: string; p_kind: string; p_title: string; p_body?: string | null; p_link_path?: string | null; p_urgency?: string | null }
        Returns: string | null
      }
      notice_audience_person_ids: {
        Args: { p_notice_id: string }
        Returns: string[]
      }
      task_recipient_person_ids: {
        Args: { p_task_id: string }
        Returns: string[]
      }
      claim_notification_deliveries: {
        Args: { p_worker: string; p_limit: number; p_lock_seconds: number; p_channel?: string | null }
        Returns: Database["public"]["Tables"]["notification_deliveries"]["Row"][]
      }
      complete_notification_delivery: {
        Args: { p_id: string; p_worker: string; p_provider_message_id?: string | null }
        Returns: boolean
      }
      fail_notification_delivery: {
        Args: { p_id: string; p_worker: string; p_error: string; p_permanent?: boolean }
        Returns: string | null
      }
      skip_notification_delivery: {
        Args: { p_id: string; p_worker: string; p_reason: string }
        Returns: boolean
      }
      disable_push_subscription: {
        Args: { p_id: string }
        Returns: boolean
      }
      mark_notifications_read: {
        Args: { p_notification_ids: string[] }
        Returns: number
      }
      mark_all_notifications_read: {
        Args: { p_organization_id: string }
        Returns: number
      }
      save_push_subscription: {
        Args: { p_organization_id: string; p_endpoint: string; p_p256dh: string; p_auth_secret: string; p_user_agent?: string | null }
        Returns: string
      }
      delete_push_subscription: {
        Args: { p_organization_id: string; p_endpoint: string }
        Returns: boolean
      }
      release_outbox_event: {
        Args: { p_id: string; p_worker: string }
        Returns: boolean
      }
      extend_outbox_lock: {
        Args: { p_id: string; p_worker: string; p_seconds: number }
        Returns: boolean
      }
      release_notification_delivery: {
        Args: { p_id: string; p_worker: string }
        Returns: boolean
      }
      escalate_overdue_task: {
        Args: { p_event_id: string }
        Returns: string[]
      }
      notice_acknowledgment_status: {
        Args: { p_notice_id: string }
        Returns: { person_id: string; acknowledged_at: string | null }[]
      }
      my_notices: {
        Args: { p_organization_id?: string | null; p_limit?: number }
        Returns: { notice_id: string; organization_id: string; location_id: string | null; title: string; body: string; urgency: string; requires_acknowledgment: boolean; publish_at: string | null; expires_at: string | null; acknowledged_at: string | null }[]
      }
      create_notifications: {
        Args: { p_event_id: string; p_person_ids: string[]; p_kind: string; p_title: string; p_summary?: string | null; p_link?: string | null; p_urgency?: string | null }
        Returns: number
      }
      worker_task_for_event: {
        Args: { p_event_id: string }
        Returns: { task_id: string; organization_id: string; location_id: string; location_name: string; title: string; status: string; priority: string; due_at: string | null; assigned_person_id: string | null; assigned_job_title_id: string | null }[]
      }
      worker_notice_for_event: {
        Args: { p_event_id: string }
        Returns: { notice_id: string; organization_id: string; location_id: string | null; title: string; status: string; urgency: string; requires_acknowledgment: boolean; publish_at: string | null; expires_at: string | null }[]
      }
      worker_notification_for_delivery: {
        Args: { p_delivery_id: string }
        Returns: { delivery_id: string; notification_id: string; organization_id: string; person_id: string; channel: string; status: string; attempts: number; kind: string; title: string; body: string | null; link_path: string | null; urgency: string }[]
      }
      worker_email_for_delivery: {
        Args: { p_delivery_id: string }
        Returns: string | null
      }
      worker_push_subscriptions_for_delivery: {
        Args: { p_delivery_id: string }
        Returns: { subscription_id: string; endpoint: string; p256dh: string; auth_secret: string }[]
      }
      can_resend_person_invite: {
        Args: { p_organization_id: string; p_person_id: string }
        Returns: boolean
      }
      worker_message_recipients_for_event: {
        Args: { p_event_id: string }
        Returns: { organization_id: string; message_id: string; person_id: string; link_path: string }[]
      }
      save_position: {
        Args: { p_organization_id: string; p_location_id: string | null; p_name: string; p_qualification_ids?: string[] | null; p_position_id?: string | null }
        Returns: string
      }
      archive_position: {
        Args: { p_position_id: string; p_archived?: boolean }
        Returns: undefined
      }
      save_qualification: {
        Args: { p_organization_id: string; p_name: string; p_qualification_id?: string | null }
        Returns: string
      }
      archive_qualification: {
        Args: { p_qualification_id: string; p_archived?: boolean }
        Returns: undefined
      }
      set_person_qualification: {
        Args: { p_organization_id: string; p_person_id: string; p_qualification_id: string; p_valid_from?: string | null; p_expires_on?: string | null }
        Returns: string
      }
      remove_person_qualification: {
        Args: { p_person_qualification_id: string }
        Returns: undefined
      }
      save_shift_template: {
        Args: { p_organization_id: string; p_location_id: string; p_name: string; p_span_days?: number | null; p_template_id?: string | null }
        Returns: string
      }
      archive_shift_template: {
        Args: { p_template_id: string; p_archived?: boolean }
        Returns: undefined
      }
      add_shift_template_item: {
        Args: { p_template_id: string; p_position_id: string; p_day_offset: number; p_start_time: string; p_duration_minutes: number; p_assigned_person_id?: string | null; p_notes?: string | null }
        Returns: string
      }
      remove_shift_template_item: {
        Args: { p_item_id: string }
        Returns: undefined
      }
      create_schedule: {
        Args: { p_organization_id: string; p_location_id: string; p_week_start: string }
        Returns: string
      }
      publish_schedule: {
        Args: { p_schedule_id: string }
        Returns: undefined
      }
      create_shift: {
        Args: { p_schedule_id: string; p_position_id: string; p_starts_at: string; p_ends_at: string; p_assigned_person_id?: string | null; p_notes?: string | null; p_override?: boolean }
        Returns: string
      }
      update_shift: {
        Args: { p_shift_id: string; p_position_id?: string | null; p_starts_at?: string | null; p_ends_at?: string | null; p_notes?: string | null; p_override?: boolean }
        Returns: undefined
      }
      assign_shift: {
        Args: { p_shift_id: string; p_person_id: string | null; p_override?: boolean }
        Returns: undefined
      }
      cancel_shift: {
        Args: { p_shift_id: string }
        Returns: undefined
      }
      request_shift_swap: {
        Args: { p_shift_id: string; p_to_person_id: string; p_counter_shift_id?: string | null; p_note?: string | null }
        Returns: string
      }
      respond_shift_swap: {
        Args: { p_swap_id: string; p_accept: boolean }
        Returns: string
      }
      decide_shift_swap: {
        Args: { p_swap_id: string; p_approve: boolean; p_override?: boolean }
        Returns: undefined
      }
      cancel_shift_swap: {
        Args: { p_swap_id: string }
        Returns: undefined
      }
      request_shift_drop: {
        Args: { p_shift_id: string; p_note?: string | null }
        Returns: string
      }
      request_shift_claim: {
        Args: { p_shift_id: string }
        Returns: string
      }
      decide_shift_claim: {
        Args: { p_claim_id: string; p_approve: boolean; p_override?: boolean }
        Returns: undefined
      }
      cancel_shift_claim: {
        Args: { p_claim_id: string }
        Returns: undefined
      }
      my_claimable_shifts: {
        Args: { p_organization_id: string; p_limit?: number }
        Returns: { shift_id: string; location_id: string; schedule_id: string; position_id: string; starts_at: string; ends_at: string }[]
      }
      add_availability: {
        Args: { p_organization_id: string; p_day_of_week: number; p_start_time: string; p_end_time: string; p_kind: string; p_effective_from?: string | null; p_effective_to?: string | null }
        Returns: string
      }
      remove_availability: {
        Args: { p_availability_id: string }
        Returns: undefined
      }
      request_time_off: {
        Args: { p_organization_id: string; p_starts_on: string; p_ends_on: string; p_reason?: string | null }
        Returns: string
      }
      cancel_time_off: {
        Args: { p_time_off_id: string }
        Returns: undefined
      }
      decide_time_off: {
        Args: { p_time_off_id: string; p_approve: boolean }
        Returns: undefined
      }
      emit_uncovered_shift_events: {
        Args: { p_within: string; p_limit?: number }
        Returns: number
      }
      worker_shift_for_event: {
        Args: { p_event_id: string }
        Returns: { shift_id: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; schedule_id: string; schedule_status: string; week_start: string; position_id: string; position_name: string; starts_at: string; ends_at: string; assigned_person_id: string | null; status: string }[]
      }
      worker_shift_event_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      shift_overrides: {
        Args: { p_schedule_id: string }
        Returns: { shift_id: string; override_kinds: string[]; override_by_person_id: string; override_at: string }[]
      }
      position_shifts_missing_qualification: {
        Args: { p_position_id: string }
        Returns: number
      }
      apply_shift_template: {
        Args: { p_schedule_id: string; p_template_id: string; p_first_day?: number }
        Returns: { shift_id: string | null; assigned_person_id: string | null; refused: string | null; item_id: string }[]
      }
      swap_candidates: {
        Args: { p_shift_id: string }
        Returns: { person_id: string; display_name: string }[]
      }
      set_staffing_switches: {
        Args: { p_organization_id: string; p_auto_approve_swaps?: boolean | null; p_first_come_open_shifts?: boolean | null }
        Returns: undefined
      }
      set_location_module: {
        Args: { p_location_id: string; p_module_key: string; p_enabled: boolean }
        Returns: undefined
      }
      save_form_template: {
        Args: { p_organization_id: string; p_location_id: string | null; p_kind: string | null; p_name: string; p_template_id?: string | null }
        Returns: string
      }
      save_form_draft: {
        Args: { p_template_id: string; p_fields: Json }
        Returns: string
      }
      publish_form_draft: {
        Args: { p_template_id: string }
        Returns: string
      }
      archive_form_template: {
        Args: { p_template_id: string; p_archived?: boolean }
        Returns: undefined
      }
      save_checklist_assignment: {
        Args: { p_organization_id: string; p_location_id: string; p_template_id: string; p_days_of_week: number[]; p_due_time: string; p_window_minutes: number; p_space_id?: string | null; p_job_title_id?: string | null; p_assignment_id?: string | null }
        Returns: string
      }
      archive_checklist_assignment: {
        Args: { p_assignment_id: string; p_archived?: boolean }
        Returns: undefined
      }
      submit_checklist_run: {
        Args: { p_answers: Json; p_run_id?: string | null; p_template_id?: string | null; p_location_id?: string | null; p_space_id?: string | null; p_client_submission_id?: string | null }
        Returns: string
      }
      generate_checklist_runs: {
        Args: { p_horizon_hours?: number }
        Returns: number
      }
      mark_missed_checklist_runs: {
        Args: never
        Returns: number
      }
      save_incident_lookup: {
        Args: { p_organization_id: string; p_kind: string; p_label: string; p_sort_order?: number | null; p_lookup_id?: string | null }
        Returns: string
      }
      reorder_incident_lookups: {
        Args: { p_organization_id: string; p_kind: string; p_lookup_ids: string[] }
        Returns: undefined
      }
      archive_incident_lookup: {
        Args: { p_lookup_id: string; p_archived?: boolean }
        Returns: undefined
      }
      submit_incident: {
        Args: { p_location_id: string; p_occurred_at: string; p_incident_type_id: string; p_severity_id: string; p_summary: string; p_client_submission_id: string; p_space_id?: string | null; p_activity_id?: string | null; p_parties?: Json; p_form_version_id?: string | null; p_answers?: Json | null }
        Returns: string
      }
      submit_accident: {
        Args: { p_location_id: string; p_occurred_at: string; p_summary: string; p_details: Json; p_client_submission_id: string; p_space_id?: string | null; p_activity_id?: string | null; p_severity_id?: string | null; p_parties?: Json; p_form_version_id?: string | null; p_answers?: Json | null }
        Returns: string
      }
      transition_incident: {
        Args: { p_incident_id: string; p_status: string; p_note?: string | null }
        Returns: undefined
      }
      add_incident_note: {
        Args: { p_incident_id: string; p_body: string }
        Returns: string
      }
      accident_summaries: {
        Args: { p_location_id: string; p_since?: string | null; p_before?: string | null; p_limit?: number }
        Returns: { incident_id: string; location_id: string; space_id: string | null; occurred_at: string; status: string; submitted_at: string; events_capped: boolean }[]
      }
      get_accident_details: {
        Args: { p_incident_id: string }
        Returns: { id: string; incident_id: string; injured_name: string; injured_age: number | null; is_minor: boolean; guardian_name: string | null; guardian_phone: string | null; body_parts: string[]; injury_types: string[]; treatment_level: string; ems_called: boolean; aed_used: boolean; care_refused: boolean; description: string; is_staff_injury: boolean; employee_person_id: string | null; reported_to_supervisor_at: string | null; lost_time: boolean | null }[]
      }
      worker_incident_for_event: {
        Args: { p_event_id: string }
        Returns: { incident_id: string; kind: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; space_id: string | null; space_name: string | null; occurred_at: string; status: string }[]
      }
      worker_incident_event_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      save_daily_log_category: {
        Args: { p_organization_id: string; p_label: string; p_sort_order?: number | null; p_category_id?: string | null }
        Returns: string
      }
      archive_daily_log_category: {
        Args: { p_category_id: string; p_archived?: boolean }
        Returns: undefined
      }
      post_daily_log_entry: {
        Args: { p_location_id: string; p_category_id: string; p_body: string; p_client_submission_id: string; p_space_id?: string | null; p_is_handoff?: boolean; p_corrects_entry_id?: string | null }
        Returns: string
      }
      mark_handoff_read: {
        Args: { p_entry_id: string }
        Returns: string
      }
      save_headcount_point: {
        Args: { p_location_id: string; p_space_id: string; p_label: string; p_times?: string[] | null; p_point_id?: string | null }
        Returns: string
      }
      archive_headcount_point: {
        Args: { p_point_id: string; p_archived?: boolean }
        Returns: undefined
      }
      record_headcount: {
        Args: { p_location_id: string; p_space_id: string; p_count: number; p_client_submission_id: string; p_counted_at?: string | null; p_point_id?: string | null; p_note?: string | null }
        Returns: string
      }
      admin_attention: {
        Args: { p_location_id: string }
        Returns: { overdue_tasks: number | null; uncovered_shifts_48h: number | null; missed_checklists_today: number | null; open_checklists_now: number | null; incidents_waiting: number | null; accidents_waiting: number | null; pending_time_off: number | null; pending_swaps_and_claims: number | null; handoffs_unread_by_me: number | null; over_capacity_today: number | null; coverage_gaps_48h: number | null; open_urgent_requests: number | null; overdue_work_orders: number | null; no_shows_today: number | null; open_punches_over_16h: number | null; audit_destruction_pending: number | null; qualifications_expiring_30d: number | null; documents_expiring_30d: number | null; overdue_invoices: number | null; unpriced_bookings: number | null; import_sources_failing: number | null; out_of_range_readings_today: number | null; missed_readings_today: number | null; lost_items_past_hold: number | null; checkouts_overdue: number | null }[]
      }
      apply_starter_checklists: {
        Args: { p_location_id: string; p_keys: string[] }
        Returns: string[]
      }
      worker_handoff_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      worker_over_capacity_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      reorder_daily_log_categories: {
        Args: { p_organization_id: string; p_ids: string[] }
        Returns: undefined
      }
      worker_place_for_event: {
        Args: { p_event_id: string }
        Returns: { location_id: string; location_name: string; space_id: string | null; space_name: string | null }[]
      }
      create_booking: {
        Args: { p_location_id: string; p_space_id: string; p_title: string; p_kind: string; p_start_at: string; p_end_at: string; p_client_submission_id: string; p_setup_minutes?: number; p_cleanup_minutes?: number; p_contact_name?: string | null; p_contact_note?: string | null; p_override?: boolean }
        Returns: string
      }
      update_booking: {
        Args: { p_booking_id: string; p_space_id: string; p_title: string; p_start_at: string; p_end_at: string; p_setup_minutes: number; p_cleanup_minutes: number; p_contact_name: string | null; p_contact_note: string | null; p_override?: boolean }
        Returns: undefined
      }
      cancel_booking: {
        Args: { p_booking_id: string }
        Returns: undefined
      }
      create_booking_series: {
        Args: { p_location_id: string; p_space_id: string; p_title: string; p_kind: string; p_days_of_week: number[]; p_start_time: string; p_duration_minutes: number; p_starts_on: string; p_ends_on: string; p_client_submission_id: string; p_setup_minutes?: number; p_cleanup_minutes?: number; p_contact_name?: string | null; p_contact_note?: string | null; p_skip_conflicts?: boolean; p_override?: boolean }
        Returns: { series_id: string | null; booking_count: number; clash_dates: string[]; closed_dates: string[]; dst_dates: string[] }[]
      }
      cancel_booking_series: {
        Args: { p_series_id: string; p_from: string }
        Returns: number
      }
      find_free_spaces: {
        Args: { p_location_id: string; p_start: string; p_end: string; p_setup_minutes?: number; p_cleanup_minutes?: number }
        Returns: { space_id: string; space_name: string; parent_space_id: string | null; space_kind_id: string; capacity: number | null }[]
      }
      save_booking_task_template: {
        Args: { p_location_id: string; p_booking_kind: string; p_task_template_id: string; p_anchor: string; p_offset_minutes: number; p_booking_task_template_id?: string | null }
        Returns: string
      }
      archive_booking_task_template: {
        Args: { p_booking_task_template_id: string; p_archived?: boolean }
        Returns: undefined
      }
      save_coverage_rule: {
        Args: { p_location_id: string; p_position_id: string; p_min_staff: number; p_booking_kind?: string | null; p_space_id?: string | null; p_space_kind_id?: string | null; p_rule_id?: string | null }
        Returns: string
      }
      archive_coverage_rule: {
        Args: { p_rule_id: string; p_archived?: boolean }
        Returns: undefined
      }
      // Phase 8 (20261225000100): drag moves, public names, public links
      move_booking: {
        Args: { p_booking_id: string; p_space_id: string; p_start_at: string; p_end_at: string }
        Returns: undefined
      }
      set_booking_public_title: {
        Args: { p_booking_id: string; p_public_title: string | null }
        Returns: undefined
      }
      set_booking_series_public_title: {
        Args: { p_series_id: string; p_public_title: string | null }
        Returns: number
      }
      payroll_export: {
        Args: {
          p_organization_id: string
          p_location_id: string | null
          p_period_start: string
          p_layout: string
          p_format: string
          p_include_unapproved?: boolean
        }
        Returns: Json
      }
      push_form: {
        Args: {
          p_template_id: string
          p_location_ids: string[]
          p_apply: boolean
          p_expect?: Json | null
          p_publish?: boolean
          p_schedule?: boolean
        }
        Returns: {
          location_id: string
          location_name: string
          outcome: string
          template_id: string | null
          fields_before: number
          fields_after: number
          assets_dropped: number
          schedule_added: number
          schedule_no_space: string[]
          schedule_left_out: number
          stamp: string
        }[]
      }
      push_workflow_rule: {
        Args: {
          p_rule_id: string
          p_location_ids: string[]
          p_apply: boolean
          p_expect?: Json | null
        }
        Returns: {
          location_id: string
          location_name: string
          outcome: string
          rule_id: string | null
          rule_enabled: boolean
          new_task_template: boolean
          stamp: string
        }[]
      }
      record_lost_item: {
        Args: {
          p_location_id: string
          p_category: string
          p_description: string
          p_client_submission_id: string
          p_space_id?: string | null
          p_found_place?: string | null
          p_kept_at?: string | null
          p_found_at?: string | null
        }
        Returns: string
      }
      update_lost_item: {
        Args: {
          p_item_id: string
          p_category: string
          p_description: string
          p_space_id?: string | null
          p_found_place?: string | null
          p_kept_at?: string | null
        }
        Returns: undefined
      }
      return_lost_item: {
        Args: {
          p_item_id: string
          p_returned_to: string
          p_note?: string | null
        }
        Returns: undefined
      }
      dispose_lost_item: {
        Args: {
          p_item_id: string
          p_disposal: string
          p_note?: string | null
        }
        Returns: undefined
      }
      reopen_lost_item: {
        Args: {
          p_item_id: string
        }
        Returns: undefined
      }
      set_lost_found_settings: {
        Args: {
          p_location_id: string
          p_hold_days: number
        }
        Returns: undefined
      }
      lost_item_details: {
        Args: {
          p_item_id: string
        }
        Returns: { item_id: string; recorded_by_name: string | null; returned_to: string | null; closing_note: string | null; closed_by_name: string | null; earlier_closings: Json }[]
      }
      set_asset_lending: {
        Args: {
          p_asset_id: string
          p_lendable: boolean
          p_loan_minutes?: number | null
        }
        Returns: undefined
      }
      lending_list: {
        Args: {
          p_location_id: string
        }
        Returns: { asset_id: string; asset_name: string; tag: string | null; asset_status: string; lendable: boolean; loan_minutes: number | null; active: boolean }[]
      }
      checkout_desk: {
        Args: {
          p_location_id: string
        }
        Returns: { asset_id: string; asset_name: string; tag: string | null; category_name: string; space_name: string | null; asset_status: string; lendable: boolean; loan_minutes: number; checkout_id: string | null; borrower_kind: string | null; borrower_name: string | null; borrower_contact: string | null; checked_out_at: string | null; due_at: string | null; overdue: boolean }[]
      }
      check_out_asset: {
        Args: {
          p_asset_id: string
          p_borrower_kind: string
          p_borrower_name: string
          p_client_submission_id: string
          p_borrower_contact?: string | null
          p_due_at?: string | null
        }
        Returns: string
      }
      extend_checkout: {
        Args: {
          p_checkout_id: string
          p_due_at: string
        }
        Returns: undefined
      }
      return_asset: {
        Args: {
          p_checkout_id: string
          p_condition?: string | null
          p_note?: string | null
        }
        Returns: undefined
      }
      save_reminder: {
        Args: {
          p_location_id: string
          p_title: string
          p_audience: string
          p_repeats: string
          p_at_time: string
          p_days_of_week?: number[] | null
          p_day_of_month?: number | null
          p_body?: string | null
          p_job_title_id?: string | null
          p_screen?: string | null
          p_reminder_id?: string | null
        }
        Returns: string
      }
      set_reminder_status: {
        Args: {
          p_reminder_id: string
          p_status: string
        }
        Returns: undefined
      }
      emit_due_reminders: {
        Args: {
          p_limit?: number
        }
        Returns: number
      }
      worker_reminder_for_event: {
        Args: {
          p_event_id: string
        }
        Returns: { reminder_id: string; organization_id: string; location_id: string; location_name: string; title: string; body: string | null; screen: string | null }[]
      }
      worker_reminder_recipients: {
        Args: {
          p_event_id: string
        }
        Returns: { person_id: string }[]
      }
      create_customer_organization: {
        Args: {
          p_name: string
          p_location_name: string
          p_timezone: string
          p_admin_first_name: string
          p_admin_last_name: string
          p_admin_email: string
        }
        Returns: { organization_id: string; location_id: string; person_id: string }[]
      }
      apply_quick_setup: {
        Args: {
          p_location_id: string
          p_plan: Json
        }
        Returns: { item: string; added: number; kept: number }[]
      }
      // RinkReports add-on (20261228000100)
      set_rink_addon: {
        Args: { p_organization_id: string; p_allowed: boolean }
        Returns: undefined
      }
      can_link_rink: {
        Args: { p_location_id: string }
        Returns: boolean
      }
      rink_link_health: {
        Args: { p_organization_id: string }
        Returns: {
          link_id: string
          last_answer_at: string | null
          last_error: string | null
          last_error_at: string | null
          counts_as_of: string | null
        }[]
      }
      start_rink_link: {
        Args: {
          p_link_id: string
          p_location_id: string
          p_rink_ref: string
          p_rink_name: string
          p_send_secret: string
          p_check_secret: string
        }
        Returns: string
      }
      end_rink_link: {
        Args: { p_link_id: string }
        Returns: undefined
      }
      set_rink_alert_work_orders: {
        Args: { p_link_id: string; p_kinds: string[] }
        Returns: undefined
      }
      issue_rink_pass: {
        Args: { p_link_id: string; p_tile: string; p_nonce: string }
        Returns: string
      }
      end_my_rink_sessions: {
        Args: never
        Returns: undefined
      }
      // anon only
      rink_pass_swap: {
        Args: { p_link_id: string; p_secret: string; p_pass: string; p_nonce: string }
        Returns: Json
      }
      // service_role only
      worker_rink_links_due: {
        Args: { p_limit?: number }
        Returns: {
          link_id: string
          rink_ref: string
          state: string
          send_secret: string
          want_counts: boolean
          end_sessions: Json
        }[]
      }
      worker_rink_link_answer: {
        Args: {
          p_link_id: string
          p_error: string | null
          p_link_state: string | null
          p_counts: Json | null
          p_counts_as_of: string | null
          p_alerts: Json | null
        }
        Returns: Json
      }
      worker_rink_alert_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string }[]
      }
      worker_rink_alert_for_event: {
        Args: { p_event_id: string }
        Returns: {
          location_id: string
          location_name: string
          location_timezone: string
          link_id: string
          kind: string
          module: string
          tile: string
          occurred_at: string
        }[]
      }
      create_work_order_from_rink_alert: {
        Args: { p_event_id: string }
        Returns: string | null
      }
      issue_my_shift_feed: {
        Args: { p_organization_id: string }
        Returns: string
      }
      turn_off_my_shift_feed: {
        Args: { p_organization_id: string }
        Returns: undefined
      }
      staff_shift_feed: {
        Args: { p_token: string }
        Returns: Json
      }
      issue_public_link: {
        Args: { p_location_id: string; p_kind: string }
        Returns: string
      }
      turn_off_public_link: {
        Args: { p_location_id: string; p_kind: string }
        Returns: undefined
      }
      set_public_link_options: {
        Args: { p_location_id: string; p_kind: string; p_show_public_titles: boolean; p_days_ahead?: number }
        Returns: undefined
      }
      // anon only
      public_facility_schedule: {
        Args: { p_token: string; p_kind: string; p_space_id?: string | null }
        Returns: Json
      }
      booking_contact: {
        Args: { p_booking_id: string }
        Returns: { contact_name: string | null; contact_note: string | null }[]
      }
      coverage_gaps: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: { booking_id: string; space_id: string; kind: string; start_at: string; end_at: string; position_id: string; required: number; scheduled: number }[]
      }
      create_booking_tasks: {
        Args: { p_event_id: string }
        Returns: number
      }
      move_booking_tasks: {
        Args: { p_event_id: string }
        Returns: number
      }
      cancel_booking_tasks: {
        Args: { p_event_id: string }
        Returns: number
      }
      emit_coverage_gap_events: {
        Args: { p_within?: unknown; p_limit?: number }
        Returns: number
      }
      worker_booking_for_event: {
        Args: { p_event_id: string }
        Returns: { booking_id: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; space_id: string; space_name: string; title: string; kind: string; start_at: string; end_at: string; status: string; series_id: string | null }[]
      }
      worker_coverage_gap_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      save_asset_category: {
        Args: { p_organization_id: string; p_label: string; p_sort_order?: number | null; p_category_id?: string | null }
        Returns: string
      }
      archive_asset_category: {
        Args: { p_category_id: string; p_archived?: boolean }
        Returns: undefined
      }
      save_asset: {
        Args: { p_location_id: string; p_category_id: string; p_name: string; p_space_id?: string | null; p_tag?: string | null; p_make?: string | null; p_model?: string | null; p_serial?: string | null; p_installed_on?: string | null; p_asset_id?: string | null }
        Returns: string
      }
      set_asset_status: {
        Args: { p_asset_id: string; p_status: string; p_reason?: string | null }
        Returns: undefined
      }
      archive_asset: {
        Args: { p_asset_id: string; p_archived?: boolean }
        Returns: undefined
      }
      report_maintenance_problem: {
        Args: { p_location_id: string; p_summary: string; p_client_submission_id: string; p_urgency?: string; p_space_id?: string | null; p_asset_id?: string | null }
        Returns: string
      }
      decline_maintenance_request: {
        Args: { p_request_id: string; p_reason: string }
        Returns: undefined
      }
      create_work_order_from_request: {
        Args: { p_request_id: string; p_title: string; p_priority?: string | null; p_due_on?: string | null; p_assigned_person_id?: string | null; p_description?: string | null }
        Returns: string
      }
      create_work_order: {
        Args: { p_location_id: string; p_title: string; p_priority?: string; p_description?: string | null; p_asset_id?: string | null; p_space_id?: string | null; p_due_on?: string | null; p_assigned_person_id?: string | null }
        Returns: string
      }
      update_work_order: {
        Args: { p_work_order_id: string; p_title: string; p_description: string | null; p_priority: string; p_due_on: string | null; p_assigned_person_id: string | null; p_status: string }
        Returns: undefined
      }
      add_work_order_update: {
        Args: { p_work_order_id: string; p_note?: string | null; p_status?: string | null; p_parts_used?: string | null; p_client_submission_id?: string | null }
        Returns: string
      }
      cancel_work_order: {
        Args: { p_work_order_id: string; p_note?: string | null }
        Returns: undefined
      }
      save_maintenance_plan: {
        Args: { p_asset_id: string; p_title: string; p_interval_count: number; p_interval_unit: string; p_next_due_on: string; p_default_assignee_person_id?: string | null; p_priority?: string; p_plan_id?: string | null }
        Returns: string
      }
      archive_maintenance_plan: {
        Args: { p_plan_id: string; p_archived?: boolean }
        Returns: undefined
      }
      booking_space_warnings: {
        Args: { p_location_id: string; p_space_id: string; p_start: string; p_end: string }
        Returns: { asset_id: string; asset_name: string; space_id: string; space_name: string; out_of_service_reason: string | null; out_of_service_since: string | null }[]
      }
      create_work_order_from_checklist_event: {
        Args: { p_event_id: string }
        Returns: string | null
      }
      open_preventive_work_orders: {
        Args: { p_limit?: number }
        Returns: number
      }
      open_missed_checklist_work_orders: {
        Args: { p_limit?: number }
        Returns: number
      }
      worker_maintenance_request_for_event: {
        Args: { p_event_id: string }
        Returns: { request_id: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; space_name: string | null; asset_name: string | null; urgency: string; status: string; created_at: string }[]
      }
      worker_maintenance_request_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      worker_work_order_for_event: {
        Args: { p_event_id: string }
        Returns: { work_order_id: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; title: string; priority: string; status: string; due_on: string | null; source: string; space_name: string | null; asset_name: string | null }[]
      }
      worker_work_order_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      clock_in: {
        Args: { p_location_id: string; p_shift_id?: string | null; p_client_submission_id?: string | null; p_latitude?: number | null; p_longitude?: number | null; p_accuracy_m?: number | null }
        Returns: string
      }
      clock_out: {
        Args: { p_punch_id: string; p_break_minutes?: number | null; p_client_submission_id?: string | null; p_latitude?: number | null; p_longitude?: number | null; p_accuracy_m?: number | null }
        Returns: string
      }
      my_open_punch: {
        Args: never
        Returns: { punch_id: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; clock_in_at: string }[]
      }
      admin_fix_punch: {
        Args: { p_punch_id: string; p_clock_in_at: string; p_clock_out_at: string | null; p_break_minutes: number; p_reason: string }
        Returns: string
      }
      admin_add_punch: {
        Args: { p_person_id: string; p_location_id: string; p_clock_in_at: string; p_clock_out_at: string | null; p_break_minutes: number; p_reason: string }
        Returns: string
      }
      time_clock_day: {
        Args: { p_location_id: string; p_date: string }
        Returns: { shift_id: string | null; punch_id: string | null; person_id: string; person_name: string; position_name: string | null; shift_starts_at: string | null; shift_ends_at: string | null; clock_in_at: string | null; clock_out_at: string | null; break_minutes: number | null; source: string | null; edited: boolean; late: boolean; early_out: boolean; no_show: boolean; missed_clock_out: boolean; unscheduled: boolean; punched_elsewhere: boolean; clock_in_geo: string | null; clock_out_geo: string | null; off_site: boolean; kiosk_name: string | null }[]
      }
      my_punches: {
        Args: { p_from: string; p_to: string }
        Returns: { punch_id: string; location_id: string; location_name: string; location_timezone: string; shift_id: string | null; shift_starts_at: string | null; shift_ends_at: string | null; clock_in_at: string; clock_out_at: string | null; break_minutes: number; source: string; edited: boolean; late: boolean; early_out: boolean; missed_clock_out: boolean; unscheduled: boolean; clock_in_geo: string; clock_out_geo: string | null; off_site: boolean; kiosk_name: string | null }[]
      }
      flag_time_clock_exceptions: {
        Args: { p_limit?: number }
        Returns: number
      }
      worker_time_clock_for_event: {
        Args: { p_event_id: string }
        Returns: { kind: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; shift_id: string | null; punch_id: string | null; starts_at: string }[]
      }
      worker_time_clock_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      worker_run_retention: {
        Args: { p_max_rows?: number; p_max_seconds?: number }
        Returns: { batches: number; archived: number; purged: number; queued: number; failed: number }[]
      }
      set_retention_setting: {
        Args: { p_organization_id: string; p_location_id: string | null; p_record_type: string; p_keep_days: number | null; p_auto_purge: boolean }
        Returns: string
      }
      retention_overview: {
        Args: { p_organization_id: string }
        Returns: { record_type: string; label: string; module_key: string | null; floor_days: number; default_days: number; keep_days: number; auto_purge: boolean; configurable: boolean; archivable: boolean; archived_until: string | null; last_run_at: string | null; last_purged_at: string | null; purged_last_time: number | null; archive_count: number; sort_order: number; last_error_at: string | null; last_error_code: string | null }[]
      }
      list_retention_archives: {
        Args: { p_organization_id: string; p_record_type?: string | null; p_limit?: number }
        Returns: { id: string; record_type: string; label: string; location_id: string | null; location_name: string | null; access: string; month: string; covers_from: string; covers_until: string; row_count: number; byte_size: number; sha256: string; created_at: string; can_download: boolean }[]
      }
      download_retention_archive: {
        Args: { p_archive_id: string }
        Returns: { file_name: string; csv: string; sha256: string }[]
      }
      approve_audit_destruction: {
        Args: { p_destruction_id: string }
        Returns: string
      }
      cancel_audit_destruction: {
        Args: { p_destruction_id: string }
        Returns: undefined
      }
      place_legal_hold: {
        Args: { p_organization_id: string; p_location_id: string | null; p_record_type: string | null; p_record_id: string | null; p_from_date: string | null; p_until_date: string | null; p_reason: string }
        Returns: string
      }
      release_legal_hold: {
        Args: { p_hold_id: string; p_reason: string }
        Returns: undefined
      }
      time_clock_settings_get: {
        Args: { p_organization_id: string }
        Returns: { pay_period_kind: string; pay_period_anchor: string; week_starts_on: number; weekly_overtime_minutes: number | null; is_default: boolean }[]
      }
      set_shift_space: {
        Args: { p_shift_id: string; p_space_id: string | null }
        Returns: undefined
      }
      set_shift_template_item_space: {
        Args: { p_item_id: string; p_space_id: string | null }
        Returns: undefined
      }
      set_time_clock_settings: {
        Args: { p_organization_id: string; p_pay_period_kind: string; p_pay_period_anchor: string | null; p_week_starts_on: number; p_weekly_overtime_minutes: number | null }
        Returns: undefined
      }
      time_clock_location_settings_get: {
        Args: { p_location_id: string }
        Returns: { geo_mode: string; radius_m: number; phone_clock_in: boolean; latitude: number | null; longitude: number | null }[]
      }
      set_time_clock_location_settings: {
        Args: { p_location_id: string; p_geo_mode: string; p_latitude: number | null; p_longitude: number | null; p_radius_m: number; p_phone_clock_in: boolean }
        Returns: undefined
      }
      pay_period_for: {
        Args: { p_organization_id: string; p_date: string }
        Returns: { starts_on: string; ends_on: string }[]
      }
      pay_periods_near: {
        Args: { p_organization_id: string; p_date: string }
        Returns: { starts_on: string; ends_on: string; is_current: boolean }[]
      }
      timesheet_summary: {
        Args: { p_location_id: string; p_period_start: string }
        Returns: { person_id: string; first_name: string; last_name: string; preferred_name: string | null; employee_number: string | null; punch_count: number; open_punches: number; worked_minutes: number; break_minutes: number; regular_minutes: number; overtime_minutes: number; edited_count: number; off_site_count: number; status: string; confirmed_at: string | null; approved_at: string | null; approved_by_name: string | null; changed_since_approval: boolean }[]
      }
      timesheet_status: {
        Args: { p_location_id: string; p_person_id: string; p_period_start: string }
        Returns: { timesheet_id: string | null; period_start: string; period_end: string; status: string; confirmed_at: string | null; approved_at: string | null; approved_by_name: string | null; punch_count: number; open_punches: number; worked_minutes: number; break_minutes: number; regular_minutes: number; overtime_minutes: number; edited_count: number; off_site_count: number; changed_since_approval: boolean; period_ended: boolean; can_confirm: boolean }[]
      }
      timesheet_detail: {
        Args: { p_location_id: string; p_person_id: string; p_period_start: string }
        Returns: { punch_id: string; local_date: string; clock_in_at: string; clock_out_at: string | null; break_minutes: number; worked_minutes: number; overtime_minutes: number; source: string; edited: boolean; clock_in_geo: string; clock_out_geo: string | null; clock_in_distance_m: number | null; clock_out_distance_m: number | null; off_site: boolean; kiosk_name: string | null; shift_id: string | null; shift_starts_at: string | null; shift_ends_at: string | null; late: boolean; early_out: boolean; missed_clock_out: boolean; unscheduled: boolean }[]
      }
      my_timesheets: {
        Args: { p_period_start: string }
        Returns: { organization_id: string; location_id: string; location_name: string; location_timezone: string; period_start: string; period_end: string; punch_count: number; open_punches: number; worked_minutes: number; break_minutes: number; regular_minutes: number; overtime_minutes: number; status: string; confirmed_at: string | null; approved_at: string | null; can_confirm: boolean }[]
      }
      confirm_timesheet: {
        Args: { p_location_id: string; p_period_start: string }
        Returns: string
      }
      approve_timesheet: {
        Args: { p_location_id: string; p_person_id: string; p_period_start: string }
        Returns: string
      }
      approve_timesheets: {
        Args: { p_location_id: string; p_period_start: string; p_person_ids: string[] }
        Returns: { person_id: string; result: string }[]
      }
      reopen_timesheet: {
        Args: { p_location_id: string; p_person_id: string; p_period_start: string; p_reason: string }
        Returns: string
      }
      payroll_report: {
        Args: { p_organization_id: string; p_location_id: string | null; p_period_start: string }
        Returns: { location_id: string; location_name: string; person_id: string; first_name: string; last_name: string; preferred_name: string | null; employee_number: string | null; regular_minutes: number; overtime_minutes: number; break_minutes: number; worked_minutes: number; status: string; approved_by_name: string | null; approved_at: string | null; open_punches: number }[]
      }
      set_my_time_clock_pin: {
        Args: { p_organization_id: string; p_pin: string }
        Returns: undefined
      }
      my_time_clock_pin: {
        Args: { p_organization_id: string }
        Returns: { has_pin: boolean; locked_until: string | null; set_at: string | null }[]
      }
      clear_time_clock_pin: {
        Args: { p_person_id: string }
        Returns: undefined
      }
      time_clock_pin_people: {
        Args: { p_location_id: string }
        Returns: { person_id: string; first_name: string; last_name: string; preferred_name: string | null; has_pin: boolean; locked_until: string | null }[]
      }
      create_time_clock_kiosk: {
        Args: { p_location_id: string; p_name: string }
        Returns: { kiosk_id: string; token: string }[]
      }
      time_clock_kiosks_list: {
        Args: { p_location_id: string }
        Returns: { id: string; name: string; created_by_name: string | null; created_at: string; last_used_at: string | null; locked_until: string | null; revoked_at: string | null }[]
      }
      revoke_time_clock_kiosk: {
        Args: { p_kiosk_id: string }
        Returns: undefined
      }
      unlock_time_clock_kiosk: {
        Args: { p_kiosk_id: string }
        Returns: undefined
      }
      kiosk_roster: {
        Args: { p_token: string }
        Returns: { kiosk_name: string; location_name: string; location_timezone: string; locked_until: string | null; person_id: string | null; display_name: string | null }[]
      }
      kiosk_check: {
        Args: { p_token: string; p_person_id: string; p_pin: string }
        Returns: { result: string; locked_until: string | null; display_name: string | null; open_punch_id: string | null; open_clock_in_at: string | null; open_location_name: string | null; open_here: boolean | null }[]
      }
      kiosk_clock_in: {
        Args: { p_token: string; p_person_id: string; p_pin: string; p_client_submission_id: string }
        Returns: { result: string; locked_until: string | null; punch_id: string | null; clock_in_at: string | null }[]
      }
      kiosk_clock_out: {
        Args: { p_token: string; p_person_id: string; p_pin: string; p_punch_id: string; p_break_minutes: number; p_client_submission_id: string }
        Returns: { result: string; locked_until: string | null; clock_out_at: string | null; worked_minutes: number | null }[]
      }
      worker_seed_login_candidates: {
        Args: never
        Returns: { id: string; organization_id: string; email: string }[]
      }
      // BEGIN PHASE 8 REQUESTS (20261225000200, hand-written)
      request_booking: {
        Args: { p_location_id: string; p_space_id: string; p_title: string; p_kind: string; p_start_at: string; p_end_at: string; p_client_submission_id: string; p_contact_name?: string | null; p_contact_note?: string | null }
        Returns: string
      }
      approve_booking_request: {
        Args: { p_request_id: string; p_override?: boolean }
        Returns: string
      }
      decline_booking_request: {
        Args: { p_request_id: string; p_reason: string }
        Returns: undefined
      }
      withdraw_booking_request: {
        Args: { p_request_id: string }
        Returns: undefined
      }
      booking_request_contact: {
        Args: { p_request_id: string }
        Returns: { contact_name: string | null; contact_note: string | null }[]
      }
      join_booking_waitlist: {
        Args: { p_location_id: string; p_space_id: string; p_window_start: string; p_window_end: string; p_client_submission_id: string }
        Returns: string
      }
      leave_booking_waitlist: {
        Args: { p_entry_id: string }
        Returns: undefined
      }
      worker_booking_request_for_event: {
        Args: { p_event_id: string }
        Returns: { request_id: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; space_id: string; space_name: string; start_at: string; end_at: string; status: string; booking_id: string | null }[]
      }
      worker_booking_request_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      worker_waitlist_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; entry_id: string; location_id: string; location_name: string; location_timezone: string; space_id: string; space_name: string; window_start: string; window_end: string }[]
      }
      // END PHASE 8 REQUESTS
      // Phase 11 (20261225000300_readings_logs)
      save_reading_type: {
        Args: { p_location_id: string; p_name: string; p_unit: string | null; p_min_value: number | null; p_max_value: number | null; p_decimals: number; p_schedule_kind: string; p_times: string[] | null; p_every_minutes: number | null; p_window_start: string | null; p_window_end: string | null; p_days: number[] | null; p_grace_minutes: number; p_space_id?: string | null; p_reading_type_id?: string | null }
        Returns: string
      }
      set_reading_type_status: {
        Args: { p_reading_type_id: string; p_status: string }
        Returns: undefined
      }
      archive_reading_type: {
        Args: { p_reading_type_id: string; p_archived?: boolean }
        Returns: undefined
      }
      apply_starter_reading_types: {
        Args: { p_location_id: string; p_keys: string[] }
        Returns: string[]
      }
      record_reading: {
        Args: { p_reading_type_id: string; p_value: number; p_client_submission_id: string; p_taken_at?: string | null; p_action_note?: string | null; p_corrects_reading_id?: string | null }
        Returns: string
      }
      readings_day: {
        Args: { p_location_id: string; p_date: string }
        Returns: { reading_id: string; reading_type_id: string; reading_type_name: string; value: number; unit: string | null; min_value: number | null; max_value: number | null; out_of_range: boolean; action_note: string | null; taken_at: string; taken_by_person_id: string; taken_by_name: string | null; corrects_reading_id: string | null; corrected: boolean; events_capped: boolean }[]
      }
      missed_logs_day: {
        Args: { p_location_id: string; p_date: string }
        Returns: { kind: string; item_id: string; subject_id: string; subject_name: string; due_at: string; covered: boolean; flagged: boolean; on_duty_names: string[] | null }[]
      }
      flag_missed_readings: {
        Args: { p_limit?: number }
        Returns: number
      }
      worker_reading_for_event: {
        Args: { p_event_id: string }
        Returns: { kind: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; subject_name: string; at: string }[]
      }
      worker_reading_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      expiring_qualifications: {
        Args: { p_organization_id: string; p_within_days?: number }
        Returns: { person_qualification_id: string; person_id: string; qualification_id: string; qualification_name: string; expires_on: string; days_left: number }[]
      }
      my_expiring_qualifications: {
        Args: { p_organization_id: string }
        Returns: { person_qualification_id: string; qualification_id: string; qualification_name: string; expires_on: string; days_left: number }[]
      }
      emit_qualification_expiry_reminders: {
        Args: { p_limit?: number }
        Returns: number
      }
      worker_qualification_for_event: {
        Args: { p_event_id: string }
        Returns: { person_qualification_id: string; qualification_name: string; expires_on: string; step: number; days_left: number; timezone: string }[]
      }
      worker_qualification_expiry_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      create_document: {
        Args: { p_organization_id: string; p_location_id: string | null; p_category_id: string; p_title: string; p_description: string | null; p_audience: string; p_expires_on: string | null; p_client_submission_id: string }
        Returns: string
      }
      update_document: {
        Args: { p_document_id: string; p_category_id: string; p_title: string; p_description: string | null; p_audience: string; p_expires_on: string | null }
        Returns: undefined
      }
      archive_document: {
        Args: { p_document_id: string; p_archived?: boolean }
        Returns: undefined
      }
      begin_document_version: {
        Args: { p_document_id: string; p_file_name: string; p_mime_type: string; p_byte_size: number; p_client_submission_id: string }
        Returns: { version_id: string; storage_path: string }[]
      }
      finish_document_version: {
        Args: { p_version_id: string }
        Returns: number
      }
      open_document_version: {
        Args: { p_version_id: string }
        Returns: { storage_path: string; file_name: string; mime_type: string; byte_size: number }[]
      }
      emit_document_expiry_reminders: {
        Args: { p_limit?: number }
        Returns: number
      }
      worker_document_for_event: {
        Args: { p_event_id: string }
        Returns: { document_id: string; location_id: string | null; title: string; category_label: string; location_name: string | null; expires_on: string; step: number; days_left: number; timezone: string }[]
      }
      worker_document_expiry_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      worker_audit_destruction_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      report_checklists: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_incidents: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_accidents: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_daily_log: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_headcounts: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_tasks: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_bookings: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_work_orders: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_time_clock: {
        Args: { p_location_id: string; p_from: string; p_to: string }
        Returns: Json
      }
      report_export: {
        Args: { p_location_id: string; p_report: string; p_from: string; p_to: string; p_format: string }
        Returns: Json
      }
      emit_period_report_events: {
        Args: { p_limit?: number }
        Returns: number
      }
      worker_period_report_for_event: {
        Args: { p_event_id: string }
        Returns: { run_id: string; organization_id: string; location_id: string; location_name: string; location_timezone: string; period: string; start_date: string; end_date: string; sent_at: string | null }[]
      }
      worker_period_report_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; modules: string[] }[]
      }
      worker_period_report_summary: {
        Args: { p_event_id: string }
        Returns: Json
      }
      worker_send_period_report: {
        Args: { p_event_id: string; p_person_ids: string[]; p_title: string; p_body: string; p_link: string }
        Returns: number
      }
      period_report_people: {
        Args: { p_location_id: string }
        Returns: { person_id: string; name: string; is_default_recipient: boolean; week: boolean; month: boolean; quarter: boolean; year: boolean }[]
      }
      set_period_report_recipient: {
        Args: { p_location_id: string; p_person_id: string; p_period: string; p_enabled: boolean }
        Returns: undefined
      }
      save_import_source: {
        Args: { p_source_id: string | null; p_location_id: string; p_name: string; p_provider: string; p_default_space_id?: string | null; p_default_kind?: string | null; p_window_past_days?: number | null; p_window_future_days?: number | null; p_daysmart_company?: string | null }
        Returns: string
      }
      set_import_source_secret: {
        Args: { p_source_id: string; p_feed_url?: string | null; p_api_key?: string | null; p_api_secret?: string | null }
        Returns: undefined
      }
      set_import_source_status: {
        Args: { p_source_id: string; p_status: string }
        Returns: undefined
      }
      save_import_place_rule: {
        Args: { p_rule_id: string | null; p_source_id: string; p_match_type: string; p_pattern: string; p_space_id: string; p_priority?: number | null }
        Returns: string
      }
      delete_import_place_rule: {
        Args: { p_rule_id: string }
        Returns: undefined
      }
      save_import_kind_rule: {
        Args: { p_rule_id: string | null; p_source_id: string; p_match_type: string; p_pattern: string; p_kind: string; p_priority?: number | null }
        Returns: string
      }
      delete_import_kind_rule: {
        Args: { p_rule_id: string }
        Returns: undefined
      }
      confirm_import_removal: {
        Args: { p_source_id: string; p_max_removals: number }
        Returns: undefined
      }
      start_import_run: {
        Args: { p_source_id: string; p_trigger: string }
        Returns: Json
      }
      import_schedule_status: {
        Args: { p_location_id: string }
        Returns: { source_id: string; name: string; provider: string; status: string; last_synced_at: string | null; last_status: string | null; stale: boolean }[]
      }
      import_run_secret: {
        Args: { p_run_id: string }
        Returns: Json
      }
      apply_import_run: {
        Args: { p_run_id: string; p_events: Json; p_window_start: string; p_window_end: string; p_complete: boolean; p_unreadable_uids?: string[]; p_skipped?: number; p_unmatched_places?: Json; p_warnings?: string[] }
        Returns: Json
      }
      fail_import_run: {
        Args: { p_run_id: string; p_error: string | null }
        Returns: undefined
      }
      import_sources_due: {
        Args: { p_limit?: number }
        Returns: string[]
      }
      worker_import_alert_for_event: {
        Args: { p_event_id: string }
        Returns: { source_id: string; organization_id: string; location_id: string; location_name: string; source_name: string; last_status: string | null }[]
      }
      worker_import_alert_recipients: {
        Args: { p_event_id: string }
        Returns: { person_id: string; reason: string }[]
      }
      save_billing_settings: {
        Args: { p_organization_id: string; p_invoice_prefix: string; p_payment_terms_days: number; p_tax_rate_bp: number; p_tax_label?: string | null; p_remit_to?: string | null; p_footer_note?: string | null }
        Returns: undefined
      }
      save_customer: {
        Args: { p_organization_id: string; p_name: string; p_contact_name?: string | null; p_email?: string | null; p_phone?: string | null; p_billing_address?: string | null; p_notes?: string | null; p_customer_id?: string | null }
        Returns: string
      }
      archive_customer: {
        Args: { p_customer_id: string; p_archived?: boolean }
        Returns: undefined
      }
      save_rate_card: {
        Args: { p_location_id: string; p_name: string; p_hourly_cents: number; p_space_id?: string | null; p_booking_kind?: string | null; p_flat_cents?: number; p_prime_days?: number[] | null; p_prime_start?: string | null; p_prime_end?: string | null; p_prime_hourly_cents?: number | null; p_active_from?: string | null; p_active_to?: string | null; p_rate_card_id?: string | null }
        Returns: string
      }
      archive_rate_card: {
        Args: { p_rate_card_id: string; p_archived?: boolean }
        Returns: undefined
      }
      quote_booking: {
        Args: { p_booking_id: string }
        Returns: { amount_cents: number | null; rate_card_id: string | null; rate_card_name: string | null; price_source: string | null; minutes: number | null; prime_minutes: number | null; reason: string | null }[]
      }
      set_booking_customer: {
        Args: { p_booking_id: string; p_customer_id: string | null }
        Returns: { charge_id: string; amount_cents: number | null; price_source: string | null; rate_card_id: string | null; contract_id: string | null }[]
      }
      set_series_customer: {
        Args: { p_series_id: string; p_customer_id: string | null }
        Returns: number
      }
      set_booking_price: {
        Args: { p_booking_id: string; p_amount_cents: number | null }
        Returns: { charge_id: string; amount_cents: number | null; price_source: string | null; rate_card_id: string | null; contract_id: string | null }[]
      }
      create_invoice_from_bookings: {
        Args: { p_location_id: string; p_customer_id: string; p_booking_ids: string[]; p_client_submission_id: string }
        Returns: string
      }
      create_manual_invoice: {
        Args: { p_location_id: string; p_customer_id: string; p_client_submission_id: string; p_notes?: string | null }
        Returns: string
      }
      add_invoice_line: {
        Args: { p_invoice_id: string; p_description: string | null; p_quantity_milli: number | null; p_unit_cents: number | null; p_booking_id?: string | null }
        Returns: string
      }
      update_invoice_line: {
        Args: { p_line_id: string; p_description: string; p_quantity_milli: number; p_unit_cents: number }
        Returns: undefined
      }
      remove_invoice_line: {
        Args: { p_line_id: string }
        Returns: undefined
      }
      update_invoice_notes: {
        Args: { p_invoice_id: string; p_notes: string | null }
        Returns: undefined
      }
      issue_invoice: {
        Args: { p_invoice_id: string }
        Returns: string
      }
      void_invoice: {
        Args: { p_invoice_id: string; p_reason: string }
        Returns: undefined
      }
      delete_draft_invoice: {
        Args: { p_invoice_id: string }
        Returns: undefined
      }
      record_payment: {
        Args: { p_invoice_id: string; p_amount_cents: number; p_paid_on: string; p_method: string; p_reference: string | null; p_client_payment_key: string }
        Returns: string
      }
      reverse_payment: {
        Args: { p_payment_id: string; p_reason: string }
        Returns: string
      }
      save_season_contract: {
        Args: { p_location_id: string; p_customer_id: string; p_name: string; p_starts_on: string; p_ends_on: string; p_hourly_cents: number; p_bill_day: number; p_contract_id?: string | null }
        Returns: string
      }
      activate_season_contract: {
        Args: { p_contract_id: string }
        Returns: undefined
      }
      cancel_season_contract: {
        Args: { p_contract_id: string }
        Returns: undefined
      }
      attach_contract_bookings: {
        Args: { p_contract_id: string; p_booking_ids?: string[]; p_series_ids?: string[] }
        Returns: { attached: number; remaining: number }[]
      }
      generate_contract_invoice_now: {
        Args: { p_contract_id: string }
        Returns: string
      }
      invoice_detail: {
        Args: { p_invoice_id: string }
        Returns: Json
      }
      billing_aging: {
        Args: { p_location_id?: string | null; p_as_of?: string | null }
        Returns: { customer_id: string; customer_name: string; current_cents: number; days_1_30_cents: number; days_31_60_cents: number; days_61_90_cents: number; over_90_cents: number; total_cents: number; invoice_count: number }[]
      }
      uninvoiced_bookings: {
        Args: { p_location_id: string; p_customer_id?: string | null }
        Returns: { booking_id: string; customer_id: string; contract_id: string | null; series_id: string | null; space_id: string; title: string; start_at: string; end_at: string; amount_cents: number | null; price_source: string | null }[]
      }
      make_contract_invoices: {
        Args: { p_today?: string | null; p_location_id?: string | null }
        Returns: number
      }
      billing_job_locations: {
        Args: { p_limit?: number }
        Returns: string[]
      }
    }
    Enums: {
      permission_level: "none" | "view" | "edit" | "admin"
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DefaultSchema = Database["public"]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof Database },
  TableName extends DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
    ? keyof (Database[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        Database[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never,
> = DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
  ? (Database[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      Database[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] & DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof Database },
  TableName extends DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
    ? keyof Database[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
  ? Database[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof Database },
  TableName extends DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
    ? keyof Database[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
  ? Database[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof Database },
  EnumName extends DefaultSchemaEnumNameOrOptions extends { schema: keyof Database }
    ? keyof Database[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never,
> = DefaultSchemaEnumNameOrOptions extends { schema: keyof Database }
  ? Database[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof Database },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends { schema: keyof Database }
    ? keyof Database[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never,
> = PublicCompositeTypeNameOrOptions extends { schema: keyof Database }
  ? Database[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  public: {
    Enums: {
      permission_level: ["none", "view", "edit", "admin"],
    },
  },
} as const
